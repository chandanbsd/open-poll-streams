ARG ELIXIR_VERSION
ARG OTP_VERSION
ARG DEBIAN_VERSION
FROM docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}

# The Phoenix project has a git dependency (heroicons), and Mix needs git to fetch it.
RUN apt-get update \
 && apt-get install -y --no-install-recommends git \
 && rm -rf /var/lib/apt/lists/*
