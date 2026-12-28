# ============================================================
# Concerto SIEM - Master Makefile
# ============================================================
# Manages the installation of the Concerto SIEM stack using Podman
# or Docker and the "compose" component.
#
# Quick start:
#   make            Show this help
#   make up         Build and start the SIEM
#   make ps         Show container status
#   make down       Stop the SIEM
#
# The following files are included at the bottom and add
# specialized targets:
#   Makefile.diag     Diagnostic and evidence targets
#   Makefile.syslog   Syslog forwarding targets
#   Makefile.proxy    Reverse proxy targets
#   Makefile.certs    Self-signed certificate targets
#
# For a full list of targets: make help
# ============================================================

# ------------------------------------------------------------
# Help (default goal)
# ------------------------------------------------------------
# Running `make` with no arguments shows this help instead of
# executing an arbitrary target.
.DEFAULT_GOAL := help

.PHONY: help
help:
	@echo ""
	@echo "Concerto SIEM - Makefile targets"
	@echo "=================================="
	@echo ""
	@echo "Installation:"
	@echo "  make up                Build and start the SIEM"
	@echo "  make up-build          Rebuild images from scratch and start"
	@echo "  make down              Stop the SIEM"
	@echo "  make ps                Show container status"
	@echo "  make clean             Stop the SIEM and remove all data"
	@echo ""
	@echo "Testing:"
	@echo "  make tests_logs        Send example logs to the SIEM"
	@echo "  make tests_idmefv2     Send example IDMEFv2 alerts"
	@echo "  make test-up           Start the NGINX test webserver"
	@echo "  make test-down         Stop the NGINX test webserver"
	@echo "  make test-clean        Remove the NGINX test webserver"
	@echo ""
	@echo "Syslog forwarding:"
	@echo "  make log-help          List syslog forwarding targets"
	@echo "  make log-status        Show current forwarding status"
	@echo "  make log-start         Enable rsyslog forwarding to the SIEM"
	@echo "  make log-stop          Disable forwarding, keep queued logs"
	@echo "  make log-clear         Disable forwarding, discard queued logs"
	@echo ""
	@echo "Reverse proxy:"
	@echo "  make proxy-help        List reverse proxy targets"
	@echo "  make proxy-up          Start the reverse proxy"
	@echo "  make proxy-down        Stop the reverse proxy"
	@echo "  make proxy-test        Test the proxy from the host"
	@echo ""
	@echo "Diagnostics:"
	@echo "  make diag-help         List all diagnostic targets"
	@echo "  make diag              Run all passive diagnostic checks"
	@echo "  make diag-quick        Quick OK/FAIL health check"
	@echo "  make diag-flow         End-to-end log and alert flow test"
	@echo "  make diag-evidence          Collect diagnostics into evidence.txt"
	@echo ""
	@echo "Certificates:"
	@echo "  make certs-help        List certificate targets"
	@echo "  make certs-init        Generate a self-signed certificate"
	@echo "  make certs-list        List existing certificates"
	@echo "  make certs-force       Force regenerate the certificate"
	@echo "  make certs-clean       Remove certificate files"
	@echo ""
	@echo "This help:"
	@echo "  make help              Show this message"
	@echo ""

# ============================================================
# System prerequisites
# ============================================================

# Elasticsearch requires vm.max_map_count >= 262144. If the
# current value is lower, this target runs automatically as a
# dependency of `up`, `up-build`, and `test-up`.
.PHONY: max_map_count
max_map_count:
	sudo sysctl -w vm.max_map_count=262144

# Only include max_map_count as a prerequisite if the current
# value is not already sufficient. This avoids an unnecessary
# sudo call on systems that are already configured correctly.
ELASTIC_MMC :=
ifneq ($(shell cat /proc/sys/vm/max_map_count),262144)
	ELASTIC_MMC := max_map_count
endif

# ============================================================
# Data directories
# ============================================================

# The main stack needs these host directories for persistent
# storage. If elasticsearch_data is missing, the stack has never
# been started on this host, so concerto_dirs is invoked to create
# the full set.
CONCERTO_DIRS :=
ifeq ($(wildcard elasticsearch_data),)
	CONCERTO_DIRS = concerto_dirs
endif

CONCERTO_DIRS_TEST := concerto_dirs-test

# Create the persistent data directories for the main stack.
# The chown ensures the containers (which run as UID 1000 for
# Elasticsearch and PostgreSQL) can write to them.
.PHONY: concerto_dirs
concerto_dirs:
	sudo mkdir -pv elasticsearch_data elasticsearch_logs kafka_logs postgres_data
	sudo chown -R 1000:0 elasticsearch_data elasticsearch_logs postgres_data

# Create the persistent data directory for the NGINX test webserver.
.PHONY: concerto_dirs-test
concerto_dirs-test:
	sudo mkdir -pv nginx_data
	sudo chown -R 1000:0 nginx_data

# ============================================================
# Prerequisite checks
# ============================================================

# Verify that podman or docker are installed, and that
# Podman is version 4 or higher or Docker is version 27 or higher.
# This target is a prerequisite of
# every target that interacts with the container runtime.
CONTAINER_BIN ?= $(shell which docker 2>/dev/null || which podman 2>/dev/null)

.PHONY: check_bin
check_bin:
ifeq ($(CONTAINER_BIN),)
	$(error "Neither docker nor podman seems to be installed")
endif
	@echo "Using container engine: $(CONTAINER_BIN)"

ifeq ($(CONTAINER_BIN),podman)
CONTAINER_VERSION_OK := $(shell $(CONTAINER_BIN) version --format '{{.Version}}' | awk -F. '$$1 >= 4 {print "yes"}')
else
CONTAINER_VERSION_OK := $(shell $(CONTAINER_BIN) version --format '{{.Client.Version}}' | awk -F. '$$1 >= 27 {print "yes"}')
endif

check_version:
ifeq (,$(CONTAINER_VERSION_OK))
	$(error $(CONTAINER_BIN) version does not meet the minimum requirements)
endif

# ============================================================
# Main stack lifecycle
# ============================================================

# Show all containers, including stopped ones.
.PHONY: ps
ps: check_bin
	sudo $(CONTAINER_BIN) ps -a

# Start the stack. The output is redirected to the `logs` file
# so the terminal stays usable. The stack runs in the background.
PROJECT_NAME  ?= concerto
COMPOSE_FILE  ?= docker-compose.yml
LOG_FILE      ?= logs

.PHONY: up
up: check_bin $(ELASTIC_MMC) $(CONCERTO_DIRS)
	@echo "[$$(date '+%H:%M:%S')] Starting Concerto SIEM..." | tee -a "$(LOG_FILE)"; \
	sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" up -d 1>>"$(LOG_FILE)" 2>&1; \
	rc=$$?; \
	wait_stack() { \
	  local timeout=180 elapsed=0; \
	  while [ "$$elapsed" -lt "$$timeout" ]; do \
	    states=$$(sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" ps -a --format '{{.State}}' 2>/dev/null || true); \
	    statuses=$$(sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" ps -a --format '{{.Status}}' 2>/dev/null || true); \
	    if echo "$$states" | grep -Eq 'created|restarting'; then \
	      sleep 3; elapsed=$$((elapsed + 3)); continue; \
	    fi; \
	    if echo "$$statuses" | grep -qi 'health: starting'; then \
	      sleep 3; elapsed=$$((elapsed + 3)); continue; \
	    fi; \
	    return 0; \
	  done; \
	  return 1; \
	}; \
	wait_stack; \
	echo "[$$(date '+%H:%M:%S')] Verifying the configuration..." | tee -a "$(LOG_FILE)"; \
	sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" up -d 1>>"$(LOG_FILE)" 2>&1; \
	rc=$$?; \
	wait_stack; \
	pending=$$(sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" ps -a --format '{{.State}}' 2>/dev/null | grep -Ec 'created|restarting' || true); \
	unhealthy=$$(sudo "$(CONTAINER_BIN)" compose -p "$(PROJECT_NAME)" -f "$(COMPOSE_FILE)" ps -a --format '{{.Status}}' 2>/dev/null | grep -ci 'unhealthy' || true); \
	if [ "$$rc" -eq 0 ] && [ "$$pending" -eq 0 ] && [ "$$unhealthy" -eq 0 ]; then \
	  echo "[$$(date '+%H:%M:%S')] Concerto SIEM is up!" | tee -a "$(LOG_FILE)"; \
	  exit 0; \
	else \
	  echo "[$$(date '+%H:%M:%S')] KO : Concerto SIEM is not started, please review the log file." | tee -a "$(LOG_FILE)"; \
	  exit 1; \
	fi

# Rebuild all images from scratch (no cache), then recreate the
# containers. Use this after changing a Dockerfile or when an
# image is suspected to be stale.
.PHONY: up-build
up-build: check_bin $(ELASTIC_MMC) $(CONCERTO_DIRS)
	(sudo $(CONTAINER_BIN) compose -p concerto -f docker-compose.yml build --no-cache 1>>logs 2>&1 && sudo $(CONTAINER_BIN) compose -p concerto -f docker-compose.yml up --build --force-recreate 1>>logs 2>&1 &)

# Stop and remove the containers of the main stack.
# Data volumes on the host are preserved.
.PHONY: down
down: check_bin proxy-down
	sudo $(CONTAINER_BIN) compose -p concerto -f docker-compose.yml down

# Remove the locally built images of the main stack.
.PHONY: clean_container
clean_container: check_bin down
	#Podman version: 	sudo $(CONTAINER_BIN) rmi localhost/concerto_setup localhost/concerto_es01 localhost/concerto_logstash localhost/concerto_kafka1 localhost/concerto_kafdrop localhost/concerto_gui localhost/concerto_postgres localhost/concerto_correlator || true
	sudo $(CONTAINER_BIN) rmi concerto-setup concerto-es01 concerto-logstash concerto-kafka1 concerto-kafdrop concerto-gui concerto-postgres concerto-correlator || true

# Full reset: stop the stack, remove images, and delete all
# persistent data. The next `make up` starts from a clean state.
.PHONY: clean
clean: clean_container certs-clean down
	sudo rm -rvf logs
	sudo rm -rvf elasticsearch_data elasticsearch_logs kafka_logs postgres_data

# ============================================================
# NGINX test webserver
# ============================================================
# A separate lightweight stack used to generate test logs
# (HTTP 200, 403, 404, 500 responses) for the SIEM.

# Start the NGINX test webserver.
.PHONY: test-up
test-up: check_bin $(ELASTIC_MMC) $(CONCERTO_DIRS_TEST)
	(sudo $(CONTAINER_BIN) compose -p concerto -f docker-compose-test.yml up 1>>logs 2>&1 &)

# Stop the NGINX test webserver.
.PHONY: test-down
test-down: check_bin
	sudo $(CONTAINER_BIN) compose -p concerto -f docker-compose-test.yml down

# Remove the NGINX test webserver image.
.PHONY: clean_container-test
clean_container-test: check_bin down-test
	sudo $(CONTAINER_BIN) rmi localhost/concerto_nginx

# Full reset of the NGINX test webserver, including its data.
.PHONY: test-clean
test-clean: clean_container-test check_bin down-test
	sudo rm -rvf nginx_data

# ============================================================
# Test data injection
# ============================================================
# These targets send example data to the running SIEM to verify
# that ingestion and detection work end to end.

# Send example syslog lines from tests/example_logs to the SIEM.
# A temporary container is built and run on the kubnet network.
.PHONY: tests-logs
tests-logs: check_bin
	sudo $(CONTAINER_BIN) build -t concerto_tests -f tests/Dockerfile tests/
	sudo $(CONTAINER_BIN) run --rm --name=concerto_tests_logs -v $(shell pwd)/tests/example_logs:/logs:Z,ro -v $(shell pwd)/tests/entrypoint_tests_logs.sh:/entrypoint.sh:Z,ro --net concerto_kubenet --network-alias tests-logs concerto_tests

# Send example IDMEFv2 alerts from tests/example_idmefv2 to the SIEM.
.PHONY: tests-idmefv2
tests-idmefv2: check_bin
	sudo $(CONTAINER_BIN) build -t concerto_tests -f tests/Dockerfile tests/
	sudo $(CONTAINER_BIN) run --rm --name=concerto_tests_idmefv2 -v $(shell pwd)/tests/example_idmefv2:/idmefv2:Z,ro -v $(shell pwd)/tests/entrypoint_tests_idmefv2.py:/entrypoint.sh:Z,ro --net concerto_kubenet --network-alias tests-idmefv2 concerto_tests

# ============================================================
# Included Makefiles
# ============================================================
# These files add targets for specific concerns. They are
# included with `-include` so that a missing file does not
# break the build. Each one provides its own *-help target.

# Diagnostic targets: diag, diag-quick, diag-flow, evidence, ...
-include Makefile.diag

# Syslog forwarding targets: log-status, log-start, log-stop, log-clear, ...
-include Makefile.syslog

# Reverse proxy targets: proxy-up, proxy-down, proxy-reload, ...
-include Makefile.proxy

# Self-signed certificate targets: certs-init, certs-force, ...
-include Makefile.certs
