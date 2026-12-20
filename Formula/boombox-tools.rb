class BoomboxTools < Formula
  desc "Prepare music and write audio to removable media for boomboxes"
  homepage "https://github.com/vasco9244/boombox-tools"
  url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.1.0/boombox-tools-1.1.0-arm64.tar.gz"
  version "1.1.0"
  sha256 "72e379e58d85175fea3e10814bede93e26e2bf77e6f9821798748a0488c84644"
  license "GPL-3.0-or-later"
  # Verified source commit: 84fa765c75b97872c33d60b055cfac4b5120edc3
  bottle do
    root_url "https://github.com/vasco9244/boombox-tools/releases/download/boombox-tools-v1.1.0"
    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "c646367c6e01e880783c413da4aaa0dec02194b0ca19661773308b9f05d75126"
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
      assert_equal "#{command} 1.1.0 (84fa765c75b97872c33d60b055cfac4b5120edc3)", shell_output("#{bin}/#{command} --version").strip
    end
    system bin/"boombox-tracks", "--self-test"
    ENV["XDG_CONFIG_HOME"] = (testpath/"settings").to_s
    system bin/"boombox-config", "--path"
    refute_predicate testpath/"settings", :exist?
    system bin/"boombox-convert"
    system bin/"boombox-writesd", "--help"
  end
end
