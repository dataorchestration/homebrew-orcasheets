cask "orcasheets" do
  arch arm: "arm64", intel: "x86_64"

  version "27.1.3"
  sha256 arm:   "4c5916414343af40914fe054638c8e2f8bfea0853544d0ef688d6d9ae73676fd",
         intel: "e89121740ab259c4d35cc2dfb219ee23305e500648c9aac21532664c1863437a"

  url "https://github.com/dataorchestration/homebrew-orcasheets/releases/download/#{version}/orcasheets_#{version}_#{arch}.dmg",
      verified: "github.com/dataorchestration/homebrew-orcasheets/"

  name "OrcaSheets"
  desc "World's Fastest Analytics Engine on your PC"
  homepage "https://orcasheets.io/"

  depends_on macos: ">= :big_sur"

  app "OrcaSheets.app"

  zap trash: "~/Library/Application Support/OrcaSheets"
end