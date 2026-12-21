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

.PHONY: all prompt_version download_files calculate_checksums update_cask create_release upload_files update_latest update_metadata update_release_notes update_github clean build

all: prompt_version download_files calculate_checksums update_cask create_release upload_files update_latest update_metadata update_release_notes update_github clean build

gitpull:
	@echo "Pulling latest changes"
	git pull origin main --rebase

prompt_version: gitpull
	@read -p "Enter the release version (e.g., 2024.8.4): " VERSION; \
	echo "VERSION=$$VERSION" > $(VERSION_FILE)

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
	echo "Register it with the gateway (it starts at 0%): see orcasheets-ai-gateway docs/app-update-rollout.md"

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

clean: update_github
	@echo "Cleaning up..."
	rm -rf ./tmp_builds
	rm -f $(SHA_FILE) $(VERSION_FILE)


build: clean
	@echo "Build completed successfully"