defmodule Cybernetic.Content.Pipeline.Runner do
  @moduledoc """
  The ingest pipeline stage chain, extracted from
  `Cybernetic.Content.Pipeline.Ingest` (Phase 4 §4, gate G5).

  Stages: Fetch (SSRF-pinned for URLs) -> Normalize -> Extract ->
  Containerize (embedding happens inside `SemanticContainer.create`).

  Two callers share this chain: the Ingest GenServer's synchronous
  path and `Cybernetic.Workers.IngestWorker`. Retry policy is NOT
  here: the HTTP fetch keeps `retry: false`, because retry lives at
  the Oban job layer (attempts with backoff), once — never nested
  inside the fetch.
  """

  require Logger

  alias Cybernetic.Content.SemanticContainer
  alias Cybernetic.Security.SSRF

  @type source :: %{
          url: String.t() | nil,
          path: String.t() | nil,
          content: binary() | nil,
          content_type: String.t() | nil
        }

  @type pipeline_result :: %{
          id: String.t(),
          status: :success | :failed | :skipped,
          container_id: String.t() | nil,
          bytes_ingested: non_neg_integer(),
          error: term() | nil,
          duration_ms: non_neg_integer()
        }

  @fetch_timeout 30_000
  # 50MB
  @max_content_size 52_428_800
  @supported_content_types ~w(
    text/plain text/html text/markdown text/csv
    application/json application/xml application/pdf
    image/png image/jpeg image/gif image/webp
  )

  @telemetry [:cybernetic, :content, :pipeline]

  # Pipeline Stages

  @doc """
  Run the stage chain for one source.

  Called by the Ingest GenServer's synchronous path and by
  `Cybernetic.Workers.IngestWorker`. The result's `id` is generated
  here; the worker replaces it with the Oban job id before
  persisting (Phase 4 §4: the queued job's public id is the Oban
  job id, and `pipeline_result.id` is that same id).
  """
  @spec run(source(), String.t(), keyword(), GenServer.server()) :: pipeline_result()
  def run(source, tenant_id, opts, container_server) do
    run_pipeline(
      source,
      tenant_id,
      opts,
      %{container_server: container_server},
      generate_job_id()
    )
  end

  @doc "Run the stage chain with a caller-assigned result id."
  @spec run(source(), String.t(), keyword(), GenServer.server(), String.t()) ::
          pipeline_result()
  def run(source, tenant_id, opts, container_server, result_id) do
    run_pipeline(source, tenant_id, opts, %{container_server: container_server}, result_id)
  end

  @spec run_pipeline(source(), String.t(), keyword(), map(), String.t()) :: pipeline_result()
  defp run_pipeline(source, tenant_id, opts, state, job_id) do
    start_time = System.monotonic_time(:millisecond)

    try do
      with {:ok, content, content_type} <- stage_fetch(source),
           {:ok, normalized} <- stage_normalize(content, content_type),
           {:ok, metadata} <- stage_extract(normalized, content_type, opts),
           {:ok, container} <- stage_containerize(normalized, tenant_id, metadata, opts, state) do
        emit_telemetry(:success, start_time, %{
          tenant_id: tenant_id,
          content_size: byte_size(normalized)
        })

        %{
          id: job_id,
          status: :success,
          container_id: container.id,
          bytes_ingested: byte_size(normalized),
          error: nil,
          duration_ms: System.monotonic_time(:millisecond) - start_time
        }
      else
        {:error, :skipped, reason} ->
          %{
            id: job_id,
            status: :skipped,
            container_id: nil,
            bytes_ingested: 0,
            error: reason,
            duration_ms: System.monotonic_time(:millisecond) - start_time
          }

        {:error, reason} ->
          emit_telemetry(:error, start_time, %{tenant_id: tenant_id, reason: reason})

          %{
            id: job_id,
            status: :failed,
            container_id: nil,
            bytes_ingested: 0,
            error: reason,
            duration_ms: System.monotonic_time(:millisecond) - start_time
          }

        unexpected ->
          emit_telemetry(:error, start_time, %{
            tenant_id: tenant_id,
            reason: {:unexpected, unexpected}
          })

          %{
            id: job_id,
            status: :failed,
            container_id: nil,
            bytes_ingested: 0,
            error: {:unexpected, unexpected},
            duration_ms: System.monotonic_time(:millisecond) - start_time
          }
      end
    rescue
      e ->
        emit_telemetry(:error, start_time, %{tenant_id: tenant_id, reason: {:exception, e}})

        %{
          id: job_id,
          status: :failed,
          container_id: nil,
          bytes_ingested: 0,
          error: {:exception, e},
          duration_ms: System.monotonic_time(:millisecond) - start_time
        }
    catch
      :exit, reason ->
        emit_telemetry(:error, start_time, %{tenant_id: tenant_id, reason: {:exit, reason}})

        %{
          id: job_id,
          status: :failed,
          container_id: nil,
          bytes_ingested: 0,
          error: {:exit, reason},
          duration_ms: System.monotonic_time(:millisecond) - start_time
        }
    end
  end

  # Stage 1: Fetch
  @spec stage_fetch(source()) :: {:ok, binary(), String.t()} | {:error, term()}
  defp stage_fetch(%{content: content} = source)
       when is_binary(content) and byte_size(content) > 0 do
    content_type =
      case Map.get(source, :content_type) do
        type when is_binary(type) and type != "" -> type
        _ -> Cybernetic.Storage.ContentType.detect(content, "application/octet-stream")
      end

    {:ok, content, content_type}
  end

  defp stage_fetch(%{path: path}) when is_binary(path) do
    case File.read(path) do
      {:ok, content} ->
        content_type = Cybernetic.Storage.ContentType.from_path(path)
        {:ok, content, content_type}

      {:error, reason} ->
        {:error, {:fetch_failed, reason}}
    end
  end

  defp stage_fetch(%{url: url}) when is_binary(url) do
    fetch_url(url)
  end

  defp stage_fetch(_), do: {:error, :invalid_source}

  # HTTP timeouts for SSRF protection (consistent with JWKSCache)
  @http_connect_timeout_ms 5_000

  @spec fetch_url(String.t()) :: {:ok, binary(), String.t()} | {:error, term()}
  defp fetch_url(url) do
    env = Application.get_env(:cybernetic, :environment, :prod)

    with {:ok, %{connect_hostname: hostname, pinned_uris: pinned_uris}} <-
           SSRF.prepare_request(url,
             env: env,
             require_https_in_prod: false,
             # Ingest is user-input; block obvious internal hosts always.
             block_internal_hosts: true,
             # In prod, also fail-closed on private/reserved IPs (DNS + literals).
             block_private_ips: env == :prod,
             block_unresolvable_hosts: env == :prod
           ),
         {:ok, response} <- pinned_get(pinned_uris, hostname) do
      case response do
        %{status: 200, body: body, headers: headers} ->
          content_type = get_content_type_header(headers)

          if byte_size(body) > @max_content_size do
            {:error, :content_too_large}
          else
            {:ok, body, content_type}
          end

        %{status: status} when status in [301, 302, 303, 307, 308] ->
          {:error, {:redirect_blocked, status}}

        %{status: status} ->
          {:error, {:http_error, status}}
      end
    else
      {:error, :internal_host_blocked} ->
        {:error, :blocked_host}

      {:error, :dns_resolution_failed} ->
        {:error, :blocked_host}

      {:error, :invalid_scheme} ->
        {:error, :invalid_url}

      {:error, :missing_host} ->
        {:error, :invalid_url}

      {:error, :https_required_in_prod} ->
        {:error, :invalid_url}

      {:error, reason} ->
        {:error, {:fetch_failed, reason}}
    end
  end

  defp pinned_get([], _hostname), do: {:error, :dns_resolution_failed}

  defp pinned_get([%URI{} = pinned_uri | rest], hostname) when is_binary(hostname) do
    case Req.get(URI.to_string(pinned_uri),
           receive_timeout: @fetch_timeout,
           connect_options: [timeout: @http_connect_timeout_ms, hostname: hostname],
           max_redirects: 0,
           retry: false
         ) do
      {:ok, _} = ok ->
        ok

      {:error, _reason} = error ->
        if rest == [] do
          error
        else
          pinned_get(rest, hostname)
        end
    end
  end

  @spec get_content_type_header([{String.t(), String.t()}]) :: String.t()
  defp get_content_type_header(headers) do
    headers
    |> Enum.find(fn {k, _v} -> String.downcase(k) == "content-type" end)
    |> case do
      {_, value} -> String.split(value, ";") |> List.first() |> String.trim()
      nil -> "application/octet-stream"
    end
  end

  # Stage 2: Normalize
  # P2: 10MB limit for HTML processing to prevent ReDoS
  @max_html_size 10_485_760

  @spec stage_normalize(binary(), String.t()) :: {:ok, binary()} | {:error, term()}
  defp stage_normalize(content, content_type) do
    cond do
      String.starts_with?(content_type, "text/html") ->
        {:ok, normalize_html(content)}

      String.starts_with?(content_type, "text/") ->
        {:ok, normalize_text(content)}

      content_type == "application/json" ->
        {:ok, normalize_json(content)}

      content_type in @supported_content_types ->
        {:ok, content}

      true ->
        # Skip unsupported content types
        {:error, :skipped, {:unsupported_content_type, content_type}}
    end
  end

  @spec normalize_html(binary()) :: binary()
  defp normalize_html(html) do
    # P2: Limit input size to prevent ReDoS attacks
    truncated =
      if byte_size(html) > @max_html_size do
        binary_part(html, 0, @max_html_size)
      else
        html
      end

    # Basic HTML to text conversion with simple patterns
    truncated
    |> String.replace(~r/<script[^>]*>.*?<\/script>/is, "")
    |> String.replace(~r/<style[^>]*>.*?<\/style>/is, "")
    |> String.replace(~r/<[^>]+>/, " ")
    |> decode_html_entities()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  @spec decode_html_entities(binary()) :: binary()
  defp decode_html_entities(text) do
    text
    |> String.replace("&nbsp;", " ")
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
  end

  @spec normalize_text(binary()) :: binary()
  defp normalize_text(text) do
    text
    |> String.replace(~r/\r\n/, "\n")
    |> String.replace(~r/\r/, "\n")
    |> String.trim()
  end

  @spec normalize_json(binary()) :: binary()
  defp normalize_json(json) do
    case Jason.decode(json) do
      {:ok, decoded} -> Jason.encode!(decoded, pretty: false)
      {:error, _} -> json
    end
  end

  # Stage 3: Extract metadata
  @spec stage_extract(binary(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  defp stage_extract(content, content_type, opts) do
    metadata = %{
      content_type: content_type,
      size: byte_size(content),
      word_count: count_words(content),
      extracted_at: DateTime.utc_now() |> DateTime.to_iso8601()
    }

    # Add source URL if available
    metadata =
      case Keyword.get(opts, :source_url) do
        nil -> metadata
        url -> Map.put(metadata, :source_url, url)
      end

    # Extract additional metadata based on content type
    metadata =
      if String.starts_with?(content_type, "text/") do
        Map.merge(metadata, extract_text_metadata(content))
      else
        metadata
      end

    {:ok, metadata}
  end

  @spec count_words(binary()) :: non_neg_integer()
  defp count_words(content) do
    content
    |> String.split(~r/\s+/)
    |> Enum.reject(&(&1 == ""))
    |> length()
  end

  @spec extract_text_metadata(binary()) :: map()
  defp extract_text_metadata(content) do
    lines = String.split(content, "\n")

    %{
      line_count: length(lines),
      char_count: String.length(content)
    }
  end

  # Stage 4 & 5: Containerize (embedding happens inside SemanticContainer.create)
  @spec stage_containerize(binary(), String.t(), map(), keyword(), map()) ::
          {:ok, SemanticContainer.t()} | {:error, term()}
  defp stage_containerize(content, tenant_id, metadata, opts, state) do
    container_opts =
      opts
      |> Keyword.put(:metadata, metadata)
      |> Keyword.put(:content_type, metadata.content_type)

    SemanticContainer.create(state.container_server, content, tenant_id, container_opts)
  end

  @spec generate_job_id() :: String.t()
  defp generate_job_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  @spec emit_telemetry(atom(), integer(), map()) :: :ok
  defp emit_telemetry(event, start_time, metadata) do
    duration = System.monotonic_time(:millisecond) - start_time

    :telemetry.execute(
      @telemetry ++ [event],
      %{duration: duration},
      metadata
    )
  end
end
