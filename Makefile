.DEFAULT_GOAL := help
SHELL         := /bin/bash
NODE_VERSION  := 22.11.0
PNPM_VERSION  := 9.12.3
# Route Vitest temp files to a local dir (avoids sandbox EACCES on macOS)
TMPDIR        := $(CURDIR)/.tmp
export TMPDIR

.PHONY: help setup install build run dev \
        test test-unit test-contract test-integration \
        test-tokens test-mutation test-fingerprint \
        test-leak test-boundary test-resilience test-load test-example \
        run-example lint fmt fmt-check typecheck security ci clean \
        cli-link cli-watch cli-unlink \
        patch chromium-build patch-check \
        docker-build docker-run docker-push \
        helm-lint helm-package helm-install helm-uninstall helm-test \
        litellm-start litellm-stop export-traces

# ── Help ──────────────────────────────────────────────────────────────────────

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

# ── Setup ─────────────────────────────────────────────────────────────────────

setup: ## Install toolchain and pinned dependencies (run once after clone)
	@echo "Node: $$(node --version)  (expected v$(NODE_VERSION))"
	@echo "pnpm: installing..."
	npm install -g pnpm@$(PNPM_VERSION) --silent
	pnpm install
	pnpm playwright install --only-shell --with-deps chromium

install: setup ## Alias for setup

# ── Build ─────────────────────────────────────────────────────────────────────

build: ## Compile TypeScript → dist/
	pnpm tsc -p tsconfig.build.json

# ── Run ───────────────────────────────────────────────────────────────────────

run: ## Run CLI locally. Usage: make run ARGS='run "book a table for 2"'
	pnpm tsx cli/index.ts $(ARGS)

dev: ## Run CLI in watch/dev mode
	pnpm tsx watch cli/index.ts

# ── The `sepia` command ───────────────────────────────────────────────────────
# `make run` goes through tsx and is never stale, so it stays the way to work on
# the CLI. These targets exist for exercising the real published artifact.

cli-link: build ## Build and put `sepia` on your PATH (points at this working tree)
	pnpm link --global
	@echo
	@echo "  sepia -> $$(command -v sepia)"
	@echo "  NOTE: this runs dist/, not your sources. After editing, run 'make build'"
	@echo "        (or leave 'make cli-watch' running) or you will execute stale code."

cli-watch: ## Recompile dist/ on every change, so the linked `sepia` stays current
	pnpm tsc -p tsconfig.build.json --watch

cli-unlink: ## Remove `sepia` from your PATH
	pnpm uninstall --global sepia || true

run-example: ## Run research-assistant example. Usage: make run-example QUERIES="TypeScript generics,Rust ownership"
	pnpm tsx examples/research-assistant/src/index.ts "$(QUERIES)"

# ── Tests ─────────────────────────────────────────────────────────────────────

test: ## Full test suite
	pnpm vitest run

test-unit: ## Unit tests (config, resolver, privacy, telemetry, actions, fingerprint)
	pnpm vitest run tests/unit

test-contract: ## Action API contract tests
	pnpm vitest run tests/contract

test-integration: ## End-to-end integration tests (requires browser engine)
	pnpm vitest run tests/integration

test-tokens: ## Token-budget tests — 20-page corpus (requires serializer + M1)
	pnpm vitest run tests/token-budget

test-mutation: ## Handle mutation stability tests (requires resolver + M2)
	pnpm vitest run tests/mutation

test-fingerprint: ## JA3/JA4 fingerprint coherence tests (requires patched Chromium + M4)
	pnpm vitest run tests/fingerprint

test-leak: ## Cross-profile isolation leak tests (requires M5)
	pnpm vitest run tests/cross-profile

test-boundary: ## Data-boundary audit tests
	pnpm vitest run tests/data-boundary

test-resilience: ## Resilience tests — slow network, dropped session (requires engine + M3)
	pnpm vitest run tests/resilience

test-load: ## NFR-6 load test — 10 concurrent isolated sessions (opt-in; heavy, not in `make ci`)
	SEPIA_LOAD_TEST=1 pnpm vitest run tests/resilience/nfr6-load.test.ts

test-example: ## Research-assistant example smoke tests (requires M3)
	pnpm vitest run tests/example

# ── Code quality ──────────────────────────────────────────────────────────────

lint: ## ESLint (enforces one-way imports, no-eval, naming rules)
	pnpm eslint .

fmt: ## Format with Prettier
	pnpm prettier --write "**/*.{ts,mjs,json,md}" --ignore-path .gitignore

fmt-check: ## Check formatting (non-destructive, used in CI)
	pnpm prettier --check "**/*.{ts,mjs,json,md}" --ignore-path .gitignore

typecheck: ## TypeScript type-check without emitting (tsc --noEmit)
	pnpm tsc --noEmit

# ── Security ──────────────────────────────────────────────────────────────────

security: ## SAST + SCA — fails on known-critical CVEs
	pnpm audit --audit-level=critical

# ── Chromium patch set (M4) ───────────────────────────────────────────────────

patch: ## Apply all patches to the Chromium checkout in patches/chromium/
	@ls patches/*.patch >/dev/null 2>&1 || { \
	  echo "No patches to apply: patches/ contains no .patch files."; \
	  echo "TLS-level fingerprinting (JA3/JA4, AC-F1/AC-F2) is NOT implemented in"; \
	  echo "this repository — see patches/README.md. What ships is JS and header"; \
	  echo "level coherence only."; \
	  exit 1; }
	@echo "Applying patch set to patches/chromium/ ..."
	@for p in patches/*.patch; do \
	  echo "  applying $$p"; \
	  patch -d patches/chromium -p1 < "$$p" || exit 1; \
	done
	@echo "All patches applied."

chromium-build: ## Build patched Chromium binary → bin/chromium (NOT AVAILABLE: no patch set)
	@ls patches/*.patch >/dev/null 2>&1 || { \
	  echo "Cannot build: patches/ contains no .patch files, so there is nothing to"; \
	  echo "apply and the result would be stock Chromium with stock TLS."; \
	  echo "JA3/JA4 fingerprinting (AC-F1/AC-F2) is unimplemented here — see"; \
	  echo "patches/README.md for what a patch set would have to do."; \
	  exit 1; }
	@echo "Building patched Chromium (this takes ~4-8 hours on first run)..."
	@echo "See patches/README.md for prerequisites."
	cd patches/chromium && ninja -C out/Release chrome

patch-check: ## Verify patches apply cleanly to the current Chromium checkout
	$(MAKE) patch && echo "Patch check passed."

# ── CI gate ───────────────────────────────────────────────────────────────────

ci: ## Exact gate run by CI: build + lint + typecheck + test + security
	$(MAKE) build
	$(MAKE) lint
	$(MAKE) typecheck
	$(MAKE) test
	$(MAKE) security

# ── Docker / OCI ──────────────────────────────────────────────────────────────

DOCKER_IMAGE  ?= sepia
DOCKER_TAG    ?= dev
DOCKER_PORT   ?= 3000

docker-build: ## Build OCI image. Usage: make docker-build [DOCKER_TAG=v0.1.0]
	docker build -t $(DOCKER_IMAGE):$(DOCKER_TAG) .

docker-run: ## Run the HTTP server in Docker. Usage: make docker-run SEPIA_API_KEY=sk-...
	docker run --rm -p $(DOCKER_PORT):3000 \
	  -e SEPIA_MODEL_ENDPOINT=$(SEPIA_MODEL_ENDPOINT) \
	  -e SEPIA_MODEL=$(SEPIA_MODEL) \
	  -e SEPIA_API_KEY=$(SEPIA_API_KEY) \
	  $(DOCKER_IMAGE):$(DOCKER_TAG)

docker-push: ## Tag and push to GHCR. Usage: make docker-push DOCKER_TAG=v0.1.0
	docker tag $(DOCKER_IMAGE):$(DOCKER_TAG) ghcr.io/mohnishbasha/sepia:$(DOCKER_TAG)
	docker push ghcr.io/mohnishbasha/sepia:$(DOCKER_TAG)

# ── Helm ──────────────────────────────────────────────────────────────────────

HELM_RELEASE  ?= sepia
HELM_NS       ?= sepia
HELM_CHART    := helm/sepia

helm-lint: ## Lint and template-render the Helm chart
	helm lint $(HELM_CHART)
	helm template $(HELM_RELEASE) $(HELM_CHART) --namespace $(HELM_NS) | kubectl apply --dry-run=client -f -

helm-test: ## Run helm-unittest chart tests (installs plugin if needed)
	@helm plugin list | grep -q unittest || helm plugin install https://github.com/helm-unittest/helm-unittest
	helm unittest $(HELM_CHART)

helm-package: ## Package the Helm chart into a .tgz
	helm package $(HELM_CHART) --destination dist/

helm-install: ## Install into the current kube context. Usage: make helm-install SEPIA_API_KEY=sk-...
	kubectl create namespace $(HELM_NS) --dry-run=client -o yaml | kubectl apply -f -
	kubectl create secret generic sepia-credentials \
	  --namespace $(HELM_NS) \
	  --from-literal=SEPIA_API_KEY=$(SEPIA_API_KEY) \
	  --dry-run=client -o yaml | kubectl apply -f -
	helm upgrade --install $(HELM_RELEASE) $(HELM_CHART) \
	  --namespace $(HELM_NS) \
	  --set existingSecret=sepia-credentials \
	  --wait

helm-uninstall: ## Uninstall from the current kube context
	helm uninstall $(HELM_RELEASE) --namespace $(HELM_NS)

# ── LiteLLM proxy ─────────────────────────────────────────────────────────────

LITELLM_PORT  ?= 4000

litellm-start: ## Start LiteLLM proxy on :4000 using config/litellm.yaml
	docker run -d --name sepia-litellm \
	  -p $(LITELLM_PORT):4000 \
	  -v "$(CURDIR)/config/litellm.yaml:/etc/litellm/litellm.yaml:ro" \
	  -e ANTHROPIC_API_KEY="$(ANTHROPIC_API_KEY)" \
	  -e OPENAI_API_KEY="$(OPENAI_API_KEY)" \
	  -e GROQ_API_KEY="$(GROQ_API_KEY)" \
	  -e LITELLM_MASTER_KEY="$(LITELLM_MASTER_KEY)" \
	  ghcr.io/berriai/litellm:main-latest \
	  --config /etc/litellm/litellm.yaml --port 4000
	@echo "LiteLLM proxy running at http://localhost:$(LITELLM_PORT)/v1"
	@echo "Dashboard: http://localhost:$(LITELLM_PORT)/ui"

litellm-stop: ## Stop and remove the LiteLLM proxy container
	docker stop sepia-litellm && docker rm sepia-litellm

# ── Training data export ──────────────────────────────────────────────────────

e2e: ## End-to-end: build -> pack -> install -> run -> deploy (E2E_DOCKER=0 skips the image)
	@bash scripts/e2e.sh

export-traces: ## Export RunTrace JSONL to ShareGPT and Alpaca formats
	@: $${TRACE_FILE:?Usage: make export-traces TRACE_FILE=traces.jsonl OUT_DIR=out}
	@: $${OUT_DIR:?Usage: make export-traces TRACE_FILE=traces.jsonl OUT_DIR=out}
	pnpm tsx scripts/export-traces.mts "$(TRACE_FILE)" "$(OUT_DIR)"

# ── Cleanup ───────────────────────────────────────────────────────────────────

clean: ## Remove build artifacts and coverage
	rm -rf dist/ coverage/ *.tsbuildinfo
	find examples -name dist -type d -exec rm -rf {} + 2>/dev/null || true
