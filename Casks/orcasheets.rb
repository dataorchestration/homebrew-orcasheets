cask "orcasheets" do
  arch arm: "arm64", intel: "x86_64"

  version "27.1.1"
  sha256 arm:   "d395d4d25ba420099030ada1ca0ad8d788e4ef4ac4dccafe9dd4438f7254d881",
         intel: "6eb3445abc23f45889a6fb8e3dde4f73ec242ec9362bd633662137d1d42f5ad3"

  url "https://github.com/dataorchestration/homebrew-orcasheets/releases/download/#{version}/orcasheets_#{version}_#{arch}.dmg",
      verified: "github.com/dataorchestration/homebrew-orcasheets/"

  name "OrcaSheets"
  desc "World's Fastest Analytics Engine on your PC"
  homepage "https://orcasheets.io/"

  depends_on macos: ">= :big_sur"

  app "OrcaSheets.app"

  zap trash: "~/Library/Application Support/OrcaSheets"
end