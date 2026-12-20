class BoomboxTools < Formula
  desc "Prepare music and write MP3 files to SD cards for boomboxes"
  homepage "https://github.com/vasco9244/boombox-tools"
  url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.0.1/boombox-tools-1.0.1-arm64.tar.gz"
  version "1.0.1"
  sha256 "23c67520dcb79016a3089c94eace0374380d72cd5ccf506678be2b0366ddc434"
  license "GPL-3.0-or-later"
  # Verified source commit: 8fabb646cde0f96089c37964341391eff5c9a974
  bottle do
    root_url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.0.1"
    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "6d4c628278322911a644523c1f2f449ba7cc11750c623173a42c8b54d694841b"
  end
  depends_on arch: :arm64
  depends_on macos: :golden_gate
  depends_on "ffmpeg"
  depends_on "yt-dlp"

  def install
    files = %w[bin libexec Helpers Resources manifest.json]
    libexec.install(*files)
    bin.install_symlink Dir[libexec/"bin/*"]
  end

  test do
    assert_predicate libexec/"Resources/LICENSE", :file?
    assert_match "SPDX-License-Identifier: GPL-3.0-or-later", (libexec/"Resources/THIRD_PARTY_NOTICES.md").read
    commands = %w[
      boombox-tracks boombox-export boombox-record
      boombox-import-file boombox-import-ytdlp boombox-info
      boombox-orphans boombox-convert boombox-writesd
    ]
    assert_equal commands.sort, bin.children.map { |entry| entry.basename.to_s }.sort
    commands.each do |command|
      assert_equal "#{command} 1.0.1 (8fabb646cde0f96089c37964341391eff5c9a974)", shell_output("#{bin}/#{command} --version").strip
    end
    system bin/"boombox-tracks", "--self-test"
    system bin/"boombox-convert"
    system bin/"boombox-writesd", "--help"
  end
end
