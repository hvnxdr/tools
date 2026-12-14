# Tools

A set of tools I've curated for a quick local development iteration.

## Install

```sh
./install.sh
```

Symlinks `tools.sh` to `~/.local/bin/tools`.

## Usage

```
Usage: tools <command> <tool>...

Commands:
  start   <tool>...              Start one or more tools
  stop    <tool>...              Stop one or more tools
  reload  <tool>...              Restart one or more tools
  autorestart on|off <tool>...   Restart tools after a crash or reboot (saved)
  ls                             List available tools
  help                           Show this help (also -h, --help)

Available tools:
  mariadb
  mysql
  mysql-legacy
  postgres
  redis
```

## Available tools

| Tool          | Image         | Port | Credentials                        |
| ------------- | ------------- | ---- | ---------------------------------- |
| `mariadb`     | mariadb:12.3  | 3306 | root/password, mariadb/password, db `app` |
| `mysql`       | mysql:8.4     | 3306 | root/password, mysql/password, db `app` |
| `mysql-legacy`| mysql:8.0     | 3307 | root/password, mysql/password, db `app` |
| `postgres`    | postgres:17   | 5432 | user `postgres`, password in `postgres/.env` (git-ignored, required), db `app` |
| `redis`       | redis:8.10-alpine | 6379 | password `password`, database `0` |

All ports bind to `127.0.0.1` only. Docker publishes ports past the host firewall, so a tool bound to every interface is reachable from the internet.

## Auto-restart

`tools autorestart on <tool>` gives the tool's containers the `unless-stopped` restart policy: they come back after a crash, a Docker daemon restart, or a reboot. `tools stop` still stops them for good. The choice is saved in `.autorestart` (git-ignored) and applied on every `start` and `reload`; turning it on or off for a running tool recreates its containers right away (data in named volumes is kept).

The policy is added through a generated compose override, so compose files stay unchanged. Services that set their own `restart` (such as a one-shot init container with `restart: "no"`) keep it. `tools ls` marks tools that have it on.

Coming back after a reboot needs the Docker service to start at boot: `sudo systemctl enable docker`.

## Examples

```sh
tools ls
tools start postgres
tools start mariadb postgres
tools reload mysql
tools stop mysql-legacy
tools autorestart on postgres redis
```
