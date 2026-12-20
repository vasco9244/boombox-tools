# Boombox Tools のライセンスと外部ソフトウェアへの謝辞

## Boombox Tools

SPDX-License-Identifier: GPL-3.0-or-later

Boombox Tools の独自のコードとドキュメントには、GNU General Public License バージョン3、または利用者が選ぶそれ以降のバージョンが適用されます。ライセンスの全文は同じフォルダの [LICENSE](LICENSE) にあります。

Boombox Tools is free software. You may redistribute it and modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License or, at your option, any later version. It is distributed without warranty, including any implied warranty of merchantability or fitness for a particular purpose. See [LICENSE](LICENSE) for the full terms.

## 外部ソフトウェアへの謝辞

- [FFmpeg](https://ffmpeg.org/) の `ffmpeg` と `ffprobe` を、音源の形式の判定、音声の抽出、MP3への変換、変換結果の検証に利用しています。[ライセンス](https://ffmpeg.org/legal.html)は基本構成がLGPL v2.1以降で、有効にした機能や外部ライブラリによって変わります。
- [yt-dlp](https://github.com/yt-dlp/yt-dlp) を、対応する動画の情報と音声の取得に利用しています。[ソースコードのライセンス](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE)はUnlicenseです。同梱するコードにより、配布形態ごとに[適用条件](https://github.com/yt-dlp/yt-dlp#licensing)が異なります。

音楽を多様な形式で扱えるようにしてきた両プロジェクトの開発者、保守担当者、貢献者の皆さまに感謝します。

Boombox Tools は別途インストールされた外部コマンドを呼び出します。FFmpegとyt-dlpの本体はこの配布物に同梱していません。それぞれのソフトウェアには各配布元のライセンスが適用されます。
