class BoomboxTools < Formula
  desc "Prepare music and write audio to removable media for boomboxes"
  homepage "https://github.com/vasco9244/boombox-tools"
  url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.1.1/boombox-tools-1.1.1-arm64.tar.gz"
  version "1.1.1"
  sha256 "b81ee243cf133a068fc78b8516cd51e7d9a4cf87d20b1de22146c5d0063e759c"
  license "GPL-3.0-or-later"
  # Verified source commit: fe374f7d02a60304b1351fb94a8066f9d76a5d89
  bottle do
    root_url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.1.1"
    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "46b6a7d3163bf22c6cd96eee455b9e44e84cb44a697773b9d894299e9018901a"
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
      boombox-orphans boombox-convert boombox-writesd boombox-config
    ]
    assert_equal commands.sort, bin.children.map { |entry| entry.basename.to_s }.sort
    commands.each do |command|
      assert_equal "#{command} 1.1.1 (fe374f7d02a60304b1351fb94a8066f9d76a5d89)", shell_output("#{bin}/#{command} --version").strip
    end
    system bin/"boombox-tracks", "--self-test"
    ENV["XDG_CONFIG_HOME"] = (testpath/"settings").to_s
    system bin/"boombox-config", "--path"
    refute_predicate testpath/"settings", :exist?
    system bin/"boombox-convert"
    system bin/"boombox-writesd", "--help"
  end
end
