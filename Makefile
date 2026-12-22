SHELL := /bin/bash
CURRENT_DATE := $(shell date +%Y-%m-%d)
SHA_FILE := .sha256_sums
VERSION_FILE := .version
NOTES_DIR := release-notes
# Per-version Tauri update manifests the gateway serves (orcasheets-ai-gateway src/app_update.ts):
# manifests/<VERSION>.json, every URL inside that version's own GitHub release. The "latest" assets are
# replaced by every release, so a manifest pointing at them breaks a staged rollout (a user offered an
# older version would download the newer file and fail its signature).
MANIFESTS_DIR := manifests
RELEASE_DOWNLOAD := https://github.com/dataorchestration/homebrew-orcasheets/releases/download
# updated-metadata.json is what app versions before the gateway updater (27.1.2 and older) read.
# LEGACY_METADATA=freeze leaves it at the release it holds, so those installs all land on that one
# (the first gateway-aware release) and every later release is offered by the gateway only.
LEGACY_METADATA ?= update
# Registering a release with the gateway (orcasheets-ai-gateway POST /v1/admin/app_releases) is what
# makes the gateway-aware app offer it; ADMIN_TOKEN is an admin user's token (recipe-manager login).
GATEWAY_URL ?= https://api.orcasheets.ai

.PHONY: register_release gateway_register all prompt_version download_files calculate_checksums update_cask create_release upload_files update_latest update_metadata update_release_notes update_github clean build

all: prompt_version download_files calculate_checksums update_cask create_release upload_files update_latest update_metadata update_release_notes update_github clean build

gitpull:
	@echo "Pulling latest changes"
	git pull origin main --rebase

prompt_version: gitpull
	@[ -n "$$ADMIN_TOKEN" ] || { echo "ERROR: export ADMIN_TOKEN (an admin's token) first: make build registers the release with the gateway"; exit 1; }
	@read -p "Enter the release version (e.g., 2024.8.4): " VERSION; \
	read -p "Gateway rollout % for $$VERSION (0-100, Enter = 0): " ROLLOUT; \
	ROLLOUT=$${ROLLOUT:-0}; \
	[[ "$$ROLLOUT" =~ ^[0-9]+$$ ]] && [ "$$ROLLOUT" -le 100 ] || { echo "ERROR: rollout must be a whole number 0-100"; exit 1; }; \
	echo "VERSION=$$VERSION" > $(VERSION_FILE); \
	echo "ROLLOUT=$$ROLLOUT" >> $(VERSION_FILE)

download_files: prompt_version
	@echo "Downloading files from S3..."
	@mkdir -p ./tmp_builds
	aws s3 cp s3://orca-sheets-build/$(CURRENT_DATE) ./tmp_builds --recursive

calculate_checksums: download_files
	@echo "Calculating checksums..."
	@> $(SHA_FILE)
	@for file in ./tmp_builds/*/*; do \
		if [[ $$file == *"x86_64"* ]]; then \
			shasum -a 256 $$file | awk '{print "APPLE_INTEL_SHA_SUM="$$1}' >> $(SHA_FILE); \
		fi; \
		if [[ $$file == *"arm64"* ]]; then \
			shasum -a 256 $$file | awk '{print "APPLE_M1_SHA_SUM="$$1}' >> $(SHA_FILE); \
		fi; \
	done
	cat $(SHA_FILE)
	@echo "SHA256 sums calculated and stored in $(SHA_FILE)"

update_cask: calculate_checksums
	@echo "Updating Cask file..."
	@source $(VERSION_FILE); \
	source $(SHA_FILE); \
	sed -e "s/VERSION_NUMBER/$$VERSION/g" \
		-e "s/ARM_SHA256/$$APPLE_M1_SHA_SUM/g" \
		-e "s/INTEL_SHA256/$$APPLE_INTEL_SHA_SUM/g" \
		Casks/orcasheets.rb.template > Casks/orcasheets.rb
	@echo "Cask file updated successfully"

create_releases: update_cask
	@echo "Creating GitHub releases..."
	@source $(VERSION_FILE); \
	gh release create $$VERSION -t "OrcaSheets $$VERSION" -n "Release notes for version $$VERSION"; \
	gh release delete latest --yes || true; \
	gh release create latest -t "OrcaSheets Latest ($$VERSION)" -n "This is the latest release of OrcaSheets (version $$VERSION)" --latest


upload_files: create_releases
	@echo "Uploading files to GitHub releases..."
	@source $(VERSION_FILE); \
	for file in ./tmp_builds/*/*; do \
		gh release upload $$VERSION $$file; \
		latest_file=$$(echo $$file | sed "s/$$VERSION/latest/"); \
		if [ "$$file" != "$$latest_file" ]; then \
			cp $$file $$latest_file; \
			gh release upload latest $$latest_file; \
			rm $$latest_file; \
		else \
			gh release upload latest $$file; \
		fi; \
	done

update_latest: upload_files
	@echo "Updating latest release..."
	@source $(VERSION_FILE); \
	gh release edit $$VERSION --latest

update_metadata: update_latest
	@echo "Updating metadata file..."
	@source $(VERSION_FILE); \
	NOTES_FILE="$(NOTES_DIR)/$$VERSION.txt"; \
	if [ -s "$$NOTES_FILE" ]; then \
		echo "Using release notes from $$NOTES_FILE"; \
		NOTES=$$(cat "$$NOTES_FILE"); \
	else \
		echo "No $$NOTES_FILE found, using default release notes"; \
		NOTES="Release version $$VERSION"; \
	fi; \
	PUB_DATE=$$(date -u +"%Y-%m-%dT%H:%M:%S.000Z"); \
	echo "Reading signature files..."; \
	DARWIN_X86_SIG=""; DARWIN_X86_URL=""; \
	DARWIN_ARM_SIG=""; DARWIN_ARM_URL=""; \
	LINUX_SIG=""; LINUX_URL=""; \
	WINDOWS_SIG=""; WINDOWS_URL=""; \
	for file in ./tmp_builds/*/*; do \
		if [ -f "$$file.sig" ]; then \
			SIG_CONTENT=$$(cat "$$file.sig"); \
			URL="$(RELEASE_DOWNLOAD)/$$VERSION/$$(basename "$$file")"; \
			if [[ $$file == *"x86_64"* ]] && [[ $$file == *".app.tar.gz" ]]; then \
				DARWIN_X86_SIG="$$SIG_CONTENT"; DARWIN_X86_URL="$$URL"; \
			elif [[ $$file == *"arm64"* ]] && [[ $$file == *".app.tar.gz" ]]; then \
				DARWIN_ARM_SIG="$$SIG_CONTENT"; DARWIN_ARM_URL="$$URL"; \
			elif [[ $$file == *"AppImage"* ]]; then \
				LINUX_SIG="$$SIG_CONTENT"; LINUX_URL="$$URL"; \
			elif [[ $$file == *".msi.zip" ]]; then \
				WINDOWS_SIG="$$SIG_CONTENT"; WINDOWS_URL="$$URL"; \
			fi; \
		fi; \
	done; \
	mkdir -p $(MANIFESTS_DIR); \
	MANIFEST="$(MANIFESTS_DIR)/$$VERSION.json"; \
	echo "Writing $$MANIFEST..."; \
	jq -n --arg version "$$VERSION" \
	   --arg notes "$$NOTES" \
	   --arg pub_date "$$PUB_DATE" \
	   --arg dx_sig "$$DARWIN_X86_SIG" --arg dx_url "$$DARWIN_X86_URL" \
	   --arg da_sig "$$DARWIN_ARM_SIG" --arg da_url "$$DARWIN_ARM_URL" \
	   --arg l_sig "$$LINUX_SIG" --arg l_url "$$LINUX_URL" \
	   --arg w_sig "$$WINDOWS_SIG" --arg w_url "$$WINDOWS_URL" \
	   'def platform($$key; $$sig; $$url): if $$sig != "" then {($$key): {signature: $$sig, url: $$url}} else {} end; \
	    {version: $$version, notes: $$notes, pub_date: $$pub_date, \
	     platforms: (platform("darwin-x86_64"; $$dx_sig; $$dx_url) + platform("darwin-aarch64"; $$da_sig; $$da_url) \
	                 + platform("linux-x86_64"; $$l_sig; $$l_url) + platform("windows-x86_64"; $$w_sig; $$w_url))}' \
	   > "$$MANIFEST" || exit 1; \
	jq -e '.platforms | length > 0' "$$MANIFEST" > /dev/null || { echo "ERROR: $$MANIFEST has no platforms (no .sig files in tmp_builds?)"; exit 1; }; \
	if [ "$(LEGACY_METADATA)" = "freeze" ]; then \
		echo "LEGACY_METADATA=freeze: updated-metadata.json left at $$(jq -r .version updated-metadata.json)"; \
	else \
		cp "$$MANIFEST" updated-metadata.json; \
		echo "updated-metadata.json is now $$VERSION"; \
	fi; \
	echo "Metadata file updated successfully"; \
	echo "manifests/$$VERSION.json is ready for the gateway"

update_release_notes: update_metadata
	@echo "Updating release-notes.json..."
	@source $(VERSION_FILE); \
	RELEASE_DATE=$$(date +"%B %-d, %Y"); \
	SECTIONS_FILE="$(NOTES_DIR)/$$VERSION.json"; \
	if [ -s "$$SECTIONS_FILE" ]; then \
		echo "Using release notes sections from $$SECTIONS_FILE"; \
		jq -e 'type == "array"' "$$SECTIONS_FILE" > /dev/null || { echo "ERROR: $$SECTIONS_FILE must be a JSON array of sections"; exit 1; }; \
		jq --arg version "$$VERSION" \
		   --arg date "$$RELEASE_DATE" \
		   --slurpfile sections "$$SECTIONS_FILE" \
		   '[{"version": $$version, "date": $$date, "sections": $$sections[0]}] + .' \
		   release-notes.json > release-notes.json.tmp && mv release-notes.json.tmp release-notes.json; \
		echo "release-notes.json updated successfully"; \
	else \
		echo "No $$SECTIONS_FILE found, skipping release-notes.json update"; \
	fi

update_github: update_release_notes
	@echo "Updating GitHub..."
	@source $(VERSION_FILE); \
	git add Casks/orcasheets.rb updated-metadata.json release-notes.json $(NOTES_DIR) $(MANIFESTS_DIR); \
	git commit -m "Update OrcaSheets Cask file and metadata for version $$VERSION"; \
	git push

# make build's step: registers the version it just pushed, at the rollout % asked for up front.
# A failure here does not undo the release; it prints the command to retry.
gateway_register: update_github
	@source $(VERSION_FILE); \
	$(MAKE) --no-print-directory register_release VERSION=$$VERSION ROLLOUT=$$ROLLOUT \
		|| echo "WARNING: not registered with the gateway; retry with: make register_release VERSION=$$VERSION ROLLOUT=$$ROLLOUT"

clean: gateway_register
	@echo "Cleaning up..."
	rm -rf ./tmp_builds
	rm -f $(SHA_FILE) $(VERSION_FILE)


build: clean
	@echo "Build completed successfully"

# Adds a published version to the gateway's app_releases, or sets its rollout %:
#   make register_release                          (asks for both; Enter = 0 %)
#   make register_release VERSION=27.1.4 ROLLOUT=10
# Sends manifests/<VERSION>.json from this checkout, so it needs that version's make build first.
# Later changes (rollout %, pause, cohorts) are easier from recipe-manager's App Updates page.
register_release:
	@[ -n "$$ADMIN_TOKEN" ] || { echo "ERROR: export ADMIN_TOKEN (an admin's token) first"; exit 1; }; \
	VERSION="$(VERSION)"; ROLLOUT="$(ROLLOUT)"; \
	[ -n "$$VERSION" ] || read -p "Version to register (e.g., 27.1.4): " VERSION; \
	[ -n "$$ROLLOUT" ] || { read -p "Rollout % for $$VERSION (0-100, Enter = 0): " ROLLOUT; ROLLOUT=$${ROLLOUT:-0}; }; \
	[[ "$$ROLLOUT" =~ ^[0-9]+$$ ]] && [ "$$ROLLOUT" -le 100 ] || { echo "ERROR: rollout must be a whole number 0-100"; exit 1; }; \
	MANIFEST="$(MANIFESTS_DIR)/$$VERSION.json"; \
	[ -s "$$MANIFEST" ] || { echo "ERROR: $$MANIFEST not found (git pull, or run make build for $$VERSION first)"; exit 1; }; \
	BODY=$$(jq -nc --arg v "$$VERSION" --argjson p "$$ROLLOUT" --slurpfile m "$$MANIFEST" \
		'{version: $$v, rollout_percentage: $$p, manifest: $$m[0]}') || exit 1; \
	RESP=$$(curl -sS -w '\n%{http_code}' -X POST "$(GATEWAY_URL)/v1/admin/app_releases" \
		-H "Authorization: Bearer $$ADMIN_TOKEN" -H 'Content-Type: application/json' -d "$$BODY") || exit 1; \
	CODE=$$(echo "$$RESP" | tail -n1); \
	echo "$$RESP" | sed '$$d'; \
	case "$$CODE" in 200|201) echo "Gateway: $$VERSION active at $$ROLLOUT%";; *) echo "ERROR: gateway answered $$CODE"; exit 1;; esac