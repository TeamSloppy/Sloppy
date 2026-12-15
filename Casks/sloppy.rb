cask "sloppy" do
  version "2.7.0"
  sha256 "72c95d8be93b003a908c23bb4ebdeac3957f986b3e94d11749b9e9e0a7c72976"

  url "https://github.com/TeamSloppy/Sloppy/releases/download/v2.7.0/Sloppy-macos-arm64.tar.gz"
  name "Sloppy"
  desc "Agent runtime and dashboard for Sloppy"
  homepage "https://github.com/TeamSloppy/Sloppy"

  binary "bin/sloppy"

  artifact "share/sloppy/dashboard", target: "#{Dir.home}/.local/share/sloppy/dashboard"
end
