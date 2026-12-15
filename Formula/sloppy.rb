class Sloppy < Formula
  desc "Agent runtime and dashboard for Sloppy"
  homepage "https://github.com/TeamSloppy/Sloppy"
  version "2.7.0"
  url "https://github.com/TeamSloppy/Sloppy/releases/download/v2.7.0/Sloppy-linux-x86_64.tar.gz"
  sha256 "42dcb10cdcc82455f22d758ed5f7cf38f1cf099c291f956f6fd937aa723d01f0"
  license "AGPL-3.0-only"

  def install
    bin.install Dir["bin/*"]
    (share/"sloppy").install Dir["share/sloppy/*"]
  end

  test do
    system "#{bin}/sloppy", "--version"
  end
end
