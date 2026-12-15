cask "orcasheets" do
  arch arm: "arm64", intel: "x86_64"

  version "27.1.2"
  sha256 arm:   "a04ae7c4ec7e2a9b274b75ebdfd2690f712d4e17561e2581dfa7525865e4848c",
         intel: "3c7a8c9b94b9d10234dae15b9d228139400bbb237fd077713cf905cc5e389938"

  url "https://github.com/dataorchestration/homebrew-orcasheets/releases/download/#{version}/orcasheets_#{version}_#{arch}.dmg",
      verified: "github.com/dataorchestration/homebrew-orcasheets/"

  name "OrcaSheets"
  desc "World's Fastest Analytics Engine on your PC"
  homepage "https://orcasheets.io/"

  depends_on macos: ">= :big_sur"

  app "OrcaSheets.app"

  zap trash: "~/Library/Application Support/OrcaSheets"
end