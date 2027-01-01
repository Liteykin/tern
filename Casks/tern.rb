cask "tern" do
  version "0.2.0"
  sha256 :no_check

  url "https://github.com/Liteykin/tern/releases/download/v#{version}/Tern-#{version}.dmg"
  name "Tern"
  desc "Calm, fast native macOS browser with tabs in a sidebar"
  homepage "https://github.com/Liteykin/tern"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"

  app "Tern.app"

  zap trash: [
    "~/Library/Application Support/Tern",
    "~/Library/Caches/com.liteykin.tern",
    "~/Library/Preferences/com.liteykin.tern.plist",
  ]
end
