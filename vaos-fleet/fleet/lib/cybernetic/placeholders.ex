defmodule Cybernetic.Placeholders do
  @moduledoc """
  The exact shipped-placeholder set, shared by the production
  boot gate and production admission config. Mirrors
  `config/validate_config.py`; keep the two in step.

  Matched case-insensitively (GitHub logins and DNS names are
  case-insensitive) and exactly -- no substring rule, so a real
  owner with a repo literally named `example-repo` is legitimate:

    * logins (owner, or a repo's owner segment): `example-owner`
      (example config), `your-login` (webhook README),
      `owner-login` (production-admission doc);
    * kernel hosts: `example.com`, `example.net`, `example.org`
      and their subdomains (RFC 2606 reserved; the admission doc
      ships `kernel.example.com`).

  `example-provider` / `example-model` exist only in the JSON
  install record (no runtime reader), so only the Python
  validator refuses those. Dev/test fixtures may still use
  `example-owner`; only production boot is gated.
  """

  @logins ~w(example-owner your-login owner-login)
  @reserved_hosts ~w(example.com example.net example.org)

  @spec logins() :: [String.t()]
  def logins, do: @logins

  @spec login?(term()) :: boolean()
  def login?(value) when is_binary(value), do: String.downcase(value) in @logins
  def login?(_other), do: false

  @doc "True when a repo's owner segment is a placeholder login."
  @spec repo?(term()) :: boolean()
  def repo?(value) when is_binary(value) do
    case String.split(value, "/", parts: 2) do
      [owner, _repo] -> login?(owner)
      _other -> false
    end
  end

  def repo?(_other), do: false

  @spec reserved_host?(term()) :: boolean()
  def reserved_host?(host) when is_binary(host) do
    host = String.downcase(host)
    Enum.any?(@reserved_hosts, &(host == &1 or String.ends_with?(host, "." <> &1)))
  end

  def reserved_host?(_other), do: false
end
