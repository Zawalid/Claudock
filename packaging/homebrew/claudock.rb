# Homebrew cask for Claudock. Lives in the tap repository Zawalid/homebrew-claudock as Casks/claudock.rb.
# `scripts/cask.sh <version>` prints this file with the version and the DMG's SHA-256 filled in.
cask "claudock" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/Zawalid/Claudock/releases/download/v#{version}/Claudock-#{version}.dmg"
  name "Claudock"
  desc "Run several Claude accounts side by side and see their limits"
  homepage "https://github.com/Zawalid/Claudock"

  depends_on macos: :tahoe

  app "Claudock.app"

  # Claudock's own folder holds the list of accounts and backups of files it changed, so it is left in place.
  zap trash: [
    "~/Library/Preferences/com.zawalid.claude-accounts.plist",
  ]
end
