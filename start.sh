#!/bin/bash
export RABBITMQ_PASSWORD="${RABBITMQ_PASSWORD:?Set RABBITMQ_PASSWORD to your local RabbitMQ password}"
export AMQP_URL="${AMQP_URL:-amqp://cybernetic:${RABBITMQ_PASSWORD}@localhost:5672}"
export POSTGRES_PASSWORD="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD must be set}"
export REDIS_PASSWORD="${REDIS_PASSWORD:?REDIS_PASSWORD must be set}"
export DATABASE_URL="postgres://cybernetic:${POSTGRES_PASSWORD}@localhost:5432/cybernetic"
export REDIS_URL="redis://default:${REDIS_PASSWORD}@localhost:6379"
# NOTE: Postgres applies POSTGRES_PASSWORD only when its data volume is
# first initialised. Changing it later will not match an existing local
# volume until the volume is reset or the password is altered in the
# running database (ALTER USER) - a mismatch there is not a regression.
export ANTHROPIC_API_KEY="placeholder"
export OPENAI_API_KEY="placeholder"
export TOGETHER_API_KEY="placeholder"
export LLM_STACK="legacy_httpoison"
export OLLAMA_ENDPOINT="http://localhost:11434"
export OTEL_EXPORTER_OTLP_ENDPOINT="http://localhost:4317"
export OTEL_SERVICE_NAME="cybernetic"
export CYBERNETIC_HMAC_SECRET="cybernetic-dev-hmac-secret"
export SECRET_KEY_BASE="cybernetic-dev-secret-key-base"
export MIX_ENV="dev"

echo "Starting Cybernetic with AMQP_URL=$AMQP_URL"
exec iex -S mix
