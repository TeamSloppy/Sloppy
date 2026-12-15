cask "sloppy-node" do
  version "2.7.0"
  sha256 "76ecf5f3a8c6cb6b51f57b28a85569f2b10e538ae38b1afe98f4462752f30175"

  url "https://github.com/TeamSloppy/Sloppy/releases/download/v2.7.0/SloppyNode-macos-arm64.tar.gz"
  name "SloppyNode"
  desc "Local computer-control executor for Sloppy"
  homepage "https://github.com/TeamSloppy/Sloppy"

  binary "bin/sloppy-node"
end
