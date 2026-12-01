# Each example's end-to-end test runs against the released nfltr and
# nfltr-relay (install.sh; NFLTR_VERSION=vX.Y.Z pins one). Needs docker,
# openssl, python3 and Go.
EXAMPLES := browser-terminal camera-stream device-gateway dotnet-fleet gpu-box home-assistant pane-view pihole remote-desktop reverse-proxy shared-database udp-service

.PHONY: check build $(EXAMPLES)
# check runs every example, then fails listing each one that failed.
check: build
	@failed=""; for e in $(EXAMPLES); do ./scripts/test-$$e.sh || failed="$$failed $$e"; done; \
	if [ -n "$$failed" ]; then echo "FAILED examples:$$failed" >&2; exit 1; fi; \
	echo "PASS: every example ($(EXAMPLES))"

build:
	go vet ./...
	go build ./...

$(EXAMPLES):
	./scripts/test-$@.sh
