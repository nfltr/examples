# Each example's end-to-end test runs against the released nfltr and
# nfltr-relay (install.sh; NFLTR_VERSION=vX.Y.Z pins one). Needs docker,
# openssl, python3 and Go; herdr-over-nfltr runs on the host instead and
# needs perl, script(1), ssh and /usr/sbin/sshd; vendor-access runs on the
# host too and needs perl and script(1).
EXAMPLES := browser-terminal camera-stream device-gateway dotnet-fleet gpu-box herdr-over-nfltr home-assistant pane-view pihole remote-desktop reverse-proxy shared-database udp-service vendor-access

.PHONY: check build cli $(EXAMPLES)
# check runs every example, then fails listing each one that failed.
check: build cli
	@failed=""; for e in $(EXAMPLES); do ./scripts/test-$$e.sh || failed="$$failed $$e"; done; \
	if [ -n "$$failed" ]; then echo "FAILED examples:$$failed" >&2; exit 1; fi; \
	echo "PASS: every example ($(EXAMPLES))"

# cli fails when an example names a command or flag the release lacks.
cli:
	./scripts/test-cli.sh

build:
	go vet ./...
	go build ./...

$(EXAMPLES):
	./scripts/test-$@.sh
