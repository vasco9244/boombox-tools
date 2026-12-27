class BoomboxTools < Formula
  desc "Prepare music and write audio to removable media for boomboxes"
  homepage "https://github.com/vasco9244/boombox-tools"
  url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.3.0/boombox-tools-1.3.0-arm64.tar.gz"
  version "1.3.0"
  sha256 "bedaaf3452a73e7b96da67872513ca1e6019738de548dc4808173aee31cea940"
  license "GPL-3.0-or-later"
  # Verified source commit: 578d3c286a0e5da43ef8c85ddae8066ec62a9a17
  bottle do
    root_url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.3.0"
    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "5f6b4699031802394580404a25dff2ac5f0450204eaa5ea0a4d627fbb30687f3"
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
      assert_equal "#{command} 1.3.0 (578d3c286a0e5da43ef8c85ddae8066ec62a9a17)", shell_output("#{bin}/#{command} --version").strip
    end
    system bin/"boombox-tracks", "--self-test"
    ENV["XDG_CONFIG_HOME"] = (testpath/"settings").to_s
    system bin/"boombox-config", "--path"
    refute_predicate testpath/"settings", :exist?
    system bin/"boombox-convert"
    system bin/"boombox-writesd", "--help"
  end
end
