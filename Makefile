# Weftplane umbrella repo — local development (T0, docs/design/design-platform.md §7).
#
# Tilt optional later: the local flow is scripts-first (kind + helm). A Tiltfile can
# wrap deploy/local/up.sh if Tilt is adopted.

CLUSTER_NAME := weftplane-dev

DEV_IMAGES := \
	weftplane-dev/weftplane-core:dev \
	weftplane-dev/weftplane-registry:dev \
	weftplane-dev/weftplane-operator:dev

.PHONY: local-up local-down local-clean

## local-up: boot the T0 skeleton topology on kind (see deploy/local/up.sh)
local-up:
	bash deploy/local/up.sh

## local-down: delete the weftplane-dev kind cluster
local-down:
	bash deploy/local/down.sh

## local-clean: local-down plus removal of the local dev images
local-clean: local-down
	docker rmi $(DEV_IMAGES) 2>/dev/null || true
