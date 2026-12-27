# Tools for tests/run.sh: the scripts are written for Ubuntu and change files in /etc
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
    ansible jq openssl gzip curl >/dev/null && rm -rf /var/lib/apt/lists/*
