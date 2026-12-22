class BoomboxTools < Formula
  desc "Prepare music and write audio to removable media for boomboxes"
  homepage "https://github.com/vasco9244/boombox-tools"
  url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.2.0/boombox-tools-1.2.0-arm64.tar.gz"
  version "1.2.0"
  sha256 "055edd1de4455d0f1745ab8f175c7cff2de5af6d767cd5d7001c59dd38292f70"
  license "GPL-3.0-or-later"
  # Verified source commit: 5d75fb879ede4084fb0d368734a60c1da41463c9
  bottle do
    root_url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.2.0"
    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "b51de5b8f11347ace0eec8660bc22ea54f0ba3b4a69b6285c7c81af2dd822f66"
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
      assert_equal "#{command} 1.2.0 (5d75fb879ede4084fb0d368734a60c1da41463c9)", shell_output("#{bin}/#{command} --version").strip
    end
    system bin/"boombox-tracks", "--self-test"
    ENV["XDG_CONFIG_HOME"] = (testpath/"settings").to_s
    system bin/"boombox-config", "--path"
    refute_predicate testpath/"settings", :exist?
    system bin/"boombox-convert"
    system bin/"boombox-writesd", "--help"
  end
end
