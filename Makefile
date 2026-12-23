# client-site-infra - one entry point for the routine jobs.
# Everything the scripts do, you can also run by hand; the Makefile is muscle memory.

SHELL := /bin/bash
SITES := $(shell python3 scripts/sitelib.py list 2>/dev/null)
NAME ?=
DOMAIN ?=
STACK ?= wordpress
SNAPSHOT ?= latest

.DEFAULT_GOAL := help

.PHONY: help edge new-site deploy down logs backup restore drill check monitors lint test

help: ## show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  sites in sites.yaml: $(SITES)"

edge: ## start (or update) the shared Caddy reverse proxy
	@./scripts/edge.sh up

new-site: ## scaffold a site: make new-site NAME=client-c DOMAIN=client-c.example.com [STACK=wordpress]
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@test -n "$(DOMAIN)" || { echo "DOMAIN is required"; exit 2; }
	@./scripts/new-site.sh "$(NAME)" "$(DOMAIN)" "$(STACK)"

deploy: ## deploy one site: make deploy NAME=client-a
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@./scripts/deploy-site.sh "$(NAME)"

down: ## stop one site without deleting data: make down NAME=client-a
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@cd sites/$(NAME) && docker compose -p $(NAME) down

logs: ## tail a site's app logs: make logs NAME=client-a
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@cd sites/$(NAME) && docker compose -p $(NAME) logs -f --tail=100 app

backup: ## back up every enabled site now (normally runs from cron)
	@./scripts/backup.sh

restore: ## restore one site: make restore NAME=client-a [SNAPSHOT=latest]
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@./scripts/restore.sh "$(NAME)" "$(SNAPSHOT)"

drill: ## restore into a throwaway stack and verify it: make drill NAME=client-a
	@test -n "$(NAME)" || { echo "NAME is required"; exit 2; }
	@./scripts/restore-drill.sh "$(NAME)"

check: ## HTTP-check every site, exit non-zero if any is down
	@./scripts/check-sites.sh

monitors: ## print the Uptime Kuma monitor list derived from sites.yaml
	@./scripts/monitors.sh

lint: ## syntax-check scripts and YAML, and validate every compose file
	@./scripts/lint.sh

test: lint ## alias for lint (there is no unit-test suite; the drill is the real test)
	@echo "ok"
