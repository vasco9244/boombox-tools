# Common presentation for the two Bash workers. Only static format strings
# pass through this table. Parameters (including labels) go straight to printf.
bb_translate() {
    bb_format=$1
    [[ ${BOOMBOX_UI:-ja} == en ]] || return 0
    case "$1" in
        'ERROR %s (出力先フォルダが実ディレクトリではありません)\n') bb_format='ERROR %s (output folder must be a real directory)\n' ;;
        'ERROR %s (出力先フォルダを作成できません)\n') bb_format='ERROR %s (cannot create output directory)\n' ;;
        '保存の有無を確認できません') bb_format='Cannot determine preview mode.' ;;
        '保存先　./converted/\n') bb_format='Destination ./converted/\n' ;;
        'SDカード・USBメモリーへの書き込み予定を確認するには、次を実行してください。\n') bb_format='To preview an SD card or USB write, run the following command.\n' ;;
        'FFmpegとffprobeを確認してください') bb_format='Check FFmpeg and ffprobe.' ;;
        'ERROR FFmpegが必要です。\n') bb_format='ERROR FFmpeg required.\n' ;;
        'INFO 対象音源を探しています。\n') bb_format='INFO Finding audio files.\n' ;;
        '入力フォルダに一時作業場所を作成できません。書き込み・検索権限を確認してください。') bb_format='Cannot stage in the input directory. Check write and search access.' ;;
        '入力フォルダ外の一時作業場所を確認できません。') bb_format='Cannot verify an external workspace.' ;;
        '計画の一時フォルダを作成できません。システムの一時領域を確認してください。') bb_format='Cannot create a preview workspace. Check temporary storage.' ;;
        '入力フォルダに一時作業場所を作成できません。権限と空き容量を確認してください。') bb_format='Cannot stage in the input folder. Check permissions and free space.' ;;
        'ABORT 中断しました。\n') bb_format='ABORT Interrupted.\n' ;;
        'ABORT 終了要求を受けました。\n') bb_format='ABORT Terminated.\n' ;;
        'ERROR 対象ファイルを列挙できません。変換は行いません。\n') bb_format='ERROR Cannot list input files. No conversion started.\n' ;;
        'INFO 対象ファイルなし\nINFO 元音源（M4A・FLAC・MP3）のあるフォルダで実行してください。直下の converted/ と work/ は対象外です。\n') bb_format='INFO No input files.\nINFO Run inside a folder with M4A, FLAC or MP3. Top-level converted/ and work/ are excluded.\n' ;;
        'INFO %d件の形式を検査しています。\n') bb_format='INFO Checking formats. Files %d.\n' ;;
        'ERROR %s (入力の音声形式を確認できません)\n') bb_format='ERROR %s (cannot verify input format)\n' ;;
        'ERROR [audio.invalid] 復号または全長確認に失敗 %s\n') bb_format='ERROR [audio.invalid] Decode or length check failed for %s\n' ;;
        'INFO ビットレートが上限を超えるか取得できません。上限または出力形式を確認してください。\n') bb_format='INFO Bitrate unavailable or over limit. Check the limit or target format.\n' ;;
        'ERROR 保存先に新規作成できません: %s\n') bb_format='ERROR Cannot create output %s\n' ;;
        'ERROR 既存の保存先を確認できません: %s\n') bb_format='ERROR Cannot verify existing output %s\n' ;;
        'ERROR 出力先の競合: %s と %s → %s / %s\n') bb_format='ERROR Output conflict %s and %s → %s / %s\n' ;;
        'ERROR 保存名を確認できません: %s\n') bb_format='ERROR Cannot verify filename %s\n' ;;
        'ERROR %s (%sのサンプル数が一致しません。宣言 %s / デコード %s)\n') bb_format='ERROR %s (%s sample count mismatch. Declared %s / decoded %s)\n' ;;
        'ERROR %s (%sの入力パケットに欠落があるか、全長を確認できません)\n') bb_format='ERROR %s (%s input packets missing or length unknown)\n' ;;
        'ERROR %s (%sの復号・ピーク検査失敗)\n') bb_format='ERROR %s (%s decode or peak check failed)\n' ;;
        '-inf（無音）') bb_format='-inf (silent)' ;;
        'INFO %s (%s 復号ピーク %s dBFS / %s samples)\n') bb_format='INFO %s (%s decoded peak %s dBFS / %s samples)\n' ;;
        'ERROR %s (%sの復号サンプル数が一致しません)\n') bb_format='ERROR %s (%s decoded sample count mismatch)\n' ;;
        'INFO %s (%s 無変換コピー / 復号ピーク %s dBFS / 超過 %s/%s)\n') bb_format='INFO %s (%s unchanged / decoded peak %s dBFS / over %s/%s)\n' ;;
        '0 dBFS超過、無変換のまま保存します') bb_format='Above 0 dBFS. Saving unchanged.' ;;
        'WARN %s (0 dBFS超過。元の%sを減衰・再圧縮せずコピーします)\n') bb_format='WARN %s (above 0 dBFS. Copying original %s without attenuation or re-encoding)\n' ;;
        'ERROR %s (%sの形式・全長を確認できません)\n') bb_format='ERROR %s (%s format or length check failed)\n' ;;
        'ERROR %s (%sのサンプル数が一致しません。宣言 %s / 復号 %s / 初回 %s)\n') bb_format='ERROR %s (%s sample count mismatch. Declared %s / decoded %s / first %s)\n' ;;
        'INFO %s (試行 %d/4 / 復号ピーク %s dBFS / 超過 %s/%s / 累積減衰 %s dB)\n') bb_format='INFO %s (attempt %d/4 / decoded peak %s dBFS / over %s/%s / attenuation %s dB)\n' ;;
        'ERROR %s (試行上限に達しても0 dBFSを超過しています)\n') bb_format='ERROR %s (still above 0 dBFS after final attempt)\n' ;;
        'ERROR [%s] %s 変換結果が書き込み条件外です。ビットレートの目標・上限やチャンネル設定を確認してください。\n') bb_format='ERROR [%s] %s Output excluded by write settings. Check bitrate, maximum and channels.\n' ;;
        'ERROR [%s] 保存先の種類・アクセス権を確認してください: %s\n') bb_format='ERROR [%s] Check destination type and access. %s\n' ;;
        'SKIP %s (出力先が存在)\n') bb_format='SKIP %s (already exists)\n' ;;
        'ERROR 入力または保存先が変更されました: %s → %s\n') bb_format='ERROR Input or destination changed. %s → %s\n' ;;
        'ERROR 出力先が通常ファイルではありません: %s → %s\n') bb_format='ERROR Destination is not a regular file. %s → %s\n' ;;
        'ERROR 既存の保存先がなくなりました: %s\n') bb_format='ERROR Existing destination disappeared. %s\n' ;;
        'ERROR %s (保存失敗)\n') bb_format='ERROR %s (save failed)\n' ;;
        'ERROR %s (変換失敗)\n') bb_format='ERROR %s (conversion failed)\n' ;;
        'SUMMARY 計画対象 %d件 / 既存 %d件 / 除外 %d件 / 失敗 %d件\n') bb_format='SUMMARY Planned %d / existing %d / excluded %d / failed %d\n' ;;
        'INFO 変換 %d件 / 無変換 %d件 / 除外 %d件\n') bb_format='INFO Encoded %d / unchanged copies %d / excluded %d\n' ;;
        'SUMMARY 成功 %d件 / スキップ %d件 / 失敗 %d件\n') bb_format='SUMMARY Saved %d / skipped %d / failed %d\n' ;;
        'INFO 失敗した曲のエラーと保存先を確認してください。保存済みの音源は残っています。\n') bb_format='INFO Check errors and destination. Saved audio retained.\n' ;;
        'INFO 全曲が条件により除外されました。今回の保存はありません。形式・上限・プロファイルを確認してください。\n') bb_format='INFO All tracks excluded. Nothing saved. Check format, limits and profile.\n' ;;
        'INFO 保存対象はすべて既存出力のためスキップしました。新規保存はありません。既存ファイルの内容を確認してください。\n') bb_format='INFO All outputs already exist. Nothing new saved. Check existing files.\n' ;;
        'WARN 書き込み予定の確認例を表示できません。保存先は ./converted/ です。\n') bb_format='WARN Cannot show a write example. Output is in ./converted/\n' ;;
        'ERROR [source.changed] コピー元のフォルダが変わりました\n') bb_format='ERROR [source.changed] Source folder changed.\n' ;;
        'ERROR 読み取れません: %s\n') bb_format='ERROR Cannot read %s\n' ;;
        'ERROR 確認中に元ファイルが変更されました: %s\n') bb_format='ERROR Source changed during verification. %s\n' ;;
        'ERROR 対象が0件のため削除しません。\n') bb_format='ERROR No eligible tracks. Nothing erased.\n' ;;
        'ERROR [media.capacity] 容量または割当単位を確認できません。\n') bb_format='ERROR [media.capacity] Cannot verify capacity or allocation unit.\n' ;;
        'ERROR [media.capacity] 容量不足: 必要見積 %s bytes / 利用可能 %s bytes / 割当単位 %s bytes\n') bb_format='ERROR [media.capacity] Need about %s bytes / available %s bytes / allocation unit %s bytes\n' ;;
        'ERROR [media.capacity] 空き容量を確認できません。\n') bb_format='ERROR [media.capacity] Free space unknown.\n' ;;
        '保持するフォルダ') bb_format='Retained directory' ;;
        'ERROR コピー先の名前が競合します: %s\n  入力: %s\n  競合相手: %s\n') bb_format='ERROR Destination name conflict %s\n  Input %s\n  Conflicts with %s\n' ;;
        'ERROR コピー先の名前を使用できません: %s（入力: %s）\n') bb_format='ERROR Invalid destination name %s (input %s)\n' ;;
        'ERROR コピー先に作成できない名前です: %s（入力: %s）\n') bb_format='ERROR Cannot create name %s (input %s)\n' ;;
        'ERROR コピー先の名前が競合します: %s\n  入力: %s\n  競合相手: 保持するフォルダ %s\n') bb_format='ERROR Destination name conflict %s\n  Input %s\n  Conflicts with retained folder %s\n' ;;
        'ERROR このファイルシステムでは消去後の名前を確認できません: %s\n') bb_format='ERROR Cannot preflight destination names on filesystem %s\n' ;;
        'ERROR 名前の検証用イメージを取り外せません: %s\n') bb_format='ERROR Cannot unmount name-check image %s\n' ;;
        'ERROR [media.changed] 削除できません: %q（削除済み %d/%d項目、コピー未開始）\n') bb_format='ERROR [media.changed] Cannot remove %q (removed %d/%d, copy not started)\n' ;;
        'ERROR [media.changed] 未承認の項目を保持: %q（削除済み %d項目、コピー未開始）\n') bb_format='ERROR [media.changed] Keeping unapproved entry %q (removed %d, copy not started)\n' ;;
        'ERROR シャッフル計画は空の状態から作成してください。\n') bb_format='ERROR Shuffle requires an empty plan.\n' ;;
        'ERROR コピー先フォルダがリンクです: %s\n') bb_format='ERROR Destination folder is a link. %s\n' ;;
        'ERROR フォルダを読めません: %s\n') bb_format='ERROR Cannot read directory %s\n' ;;
        'ERROR 未対応の順序: %s\n') bb_format='ERROR Unsupported order %s\n' ;;
        'INFO フォルダ: %s\n') bb_format='INFO Folder %s\n' ;;
        'ERROR コピー先がフォルダまたはリンクです: %s\n') bb_format='ERROR Destination is a folder or link. %s\n' ;;
        'ERROR [media.file_size] FAT上限以上 %s\n') bb_format='ERROR [media.file_size] Exceeds FAT maximum %s\n' ;;
        '入力形式を確認してください') bb_format='Check input format.' ;;
        'ERROR コピー先がリンクです: %s\n') bb_format='ERROR Destination is a link. %s\n' ;;
        'ERROR コピー先フォルダが変更されました: %s\n') bb_format='ERROR Destination folder changed. %s\n' ;;
        'ERROR コピー先がリンクです。\n') bb_format='ERROR Destination is a link.\n' ;;
        'ERROR コピー先のルートが見つかりません。\n') bb_format='ERROR Destination root missing.\n' ;;
        'ERROR コピー先の媒体またはフォルダが変更されました。\n') bb_format='ERROR Destination medium or folder changed.\n' ;;
        'ERROR コピー中に元ファイルが変更されました: %s\n') bb_format='ERROR Source changed while copying. %s\n' ;;
        'ERROR コピー先がすでに存在します: %s\n') bb_format='ERROR Destination already exists. %s\n' ;;
        'ERROR [media.verify] コピー照合失敗 %s\n') bb_format='ERROR [media.verify] Copy verification failed %s\n' ;;
        'WARN [media.other] 音源として確認できません %q\n') bb_format='WARN [media.other] Cannot verify as audio %q\n' ;;
        'INFO 音楽以外の利用者ファイル: %d件\n') bb_format='INFO Non-audio user files %d\n' ;;
        '容量と割当単位を確認してください') bb_format='Check capacity and allocation unit.' ;;
        '媒体の接続と登録を確認してください') bb_format='Check media connection and registration.' ;;
        'INFO 媒体 %s\n') bb_format='INFO Medium %s\n' ;;
        'ffprobeを確認してください') bb_format='Check ffprobe.' ;;
        'ERROR コピー元フォルダを確認できません。\n') bb_format='ERROR Cannot verify source directory.\n' ;;
        'ERROR コピー先がコピー元と同じか、その配下にあります。\n') bb_format='ERROR Destination matches or is under the source.\n' ;;
        'ERROR SDカード内からは実行できません。\n') bb_format='ERROR Cannot run from the target card.\n' ;;
        'INFO 前回分・中断時の残存音源も条件に合えば対象です。\n') bb_format='INFO Matching files from previous or interrupted runs are included.\n' ;;
        'INFO 配下を再帰検索するため、元音源・旧 work/・converted/ が混ざる場合があります。変換結果だけなら converted/ 内で実行してください。\n') bb_format='INFO Recursive search may mix originals, work/ and converted/. Run inside converted/ for converted results alone.\n' ;;
        'INFO コピー元: %s\nINFO コピー先: %s\n') bb_format='INFO Source %s\nINFO Destination %s\n' ;;
        'INFO コピー順: %s\n') bb_format='INFO Copy order %s\n' ;;
        'INFO 配置: SDカード直下へ全曲を集約（連番 + 元のファイル名）\n') bb_format='INFO Layout flat, all tracks in the volume root (sequence number + original filename)\n' ;;
        'INFO コピー元を探索し、形式を検査しています。\n') bb_format='INFO Scanning source and checking formats.\n' ;;
        'INFO MP3 %d / AAC %d / FLAC %d / ALAC %d / 除外 %d\n') bb_format='INFO MP3 %d / AAC %d / FLAC %d / ALAC %d / excluded %d\n' ;;
        'INFO 全曲が条件により除外されました。コピー元と、形式・上限・プロファイルを確認してください。\n') bb_format='INFO All tracks excluded. Check folder, format, limits and profile.\n' ;;
        'INFO 現在のフォルダ以下に対象音源がありません。コピー元を確認してください。\n') bb_format='INFO No audio under this folder. Check source.\n' ;;
        'INFO 変換結果だけの予定を確認する例です。形式・プロファイルは音源と媒体に合わせて指定してください。\n') bb_format='INFO Example for converted results only. Adjust format and profile to your files and medium.\n' ;;
        'INFO 変換が必要な場合は、元音源のあるフォルダで先に boombox-convert を実行してください。\n') bb_format='INFO To convert first, run boombox-convert in your source folder.\n' ;;
        '全曲が条件外です') bb_format='All tracks excluded.' ;;
        '音源がありません') bb_format='No audio found.' ;;
        'INFO 書き込み先の既存ファイルを検査します。曲数や媒体によっては数分かかります。\n') bb_format='INFO Checking existing destination files. This can take several minutes.\n' ;;
        'INFO 消去範囲 %s 内の直下のmacOS管理フォルダを除く全項目\n') bb_format='INFO Erase scope: everything under %s except top-level macOS management directories\n' ;;
        '音楽以外の項目または状態変化を確認してください') bb_format='Check for non-audio files or changes.' ;;
        'ERROR [media.unsafe] 消去できません') bb_format='ERROR [media.unsafe] Cannot erase.' ;;
        '容量を確認してください') bb_format='Check capacity.' ;;
        '保持対象と競合しています') bb_format='Conflict with retained entry.' ;;
        '保存名を確認してください') bb_format='Check filenames.' ;;
        'コピー元を確認してください') bb_format='Check source.' ;;
        'ERROR 事前検査中にSDカードが変更されました。\n') bb_format='ERROR Card changed during preflight.\n' ;;
        'INFO 削除後のコピー対象: %s曲 / 合計 %s bytes\n') bb_format='INFO After erasing, copy tracks %s / total %s bytes\n' ;;
        'ERROR 削除確認にはターミナルからの実行が必要です。\n') bb_format='ERROR A terminal is required to confirm erasure.\n' ;;
        '\nINFO 警告: %s 内の利用者データ（隠し項目を含む）を削除します。直下のmacOS管理フォルダは保持します。\n') bb_format='\nINFO WARNING: All user data including hidden entries on %s will be erased. Top-level macOS management directories will be retained.\n' ;;
        'INFO 本当に削除してよければ %s と入力してください: ') bb_format='INFO To approve erasure, type %s: ' ;;
        'ABORT キャンセルしました。削除・コピーは行いません。\n') bb_format='ABORT Cancelled. Nothing erased or copied.\n' ;;
        'ERROR [media.changed] 媒体または内容が変わったため中止します。\n') bb_format='ERROR [media.changed] Medium or contents changed. Stopping.\n' ;;
        'START SDカードの利用者データを削除しています。\n') bb_format='START Erasing user data from the card.\n' ;;
        'ERROR 消去後にSDカードの接続状態が変わったため、コピーを中止します。\n') bb_format='ERROR Card connection changed after erasure. Copy stopped.\n' ;;
        'INFO 削除が完了しました。音源をコピーします。\n') bb_format='INFO Erasure complete. Copying audio.\n' ;;
        'ERROR [media.copy] 照合済み %s/%s曲\n') bb_format='ERROR [media.copy] Verified %s/%s tracks\n' ;;
        'SUMMARY コピー完了: %s曲\n') bb_format='SUMMARY Copies verified %s\n' ;;
        'ERROR 処理を中止しました（行 %s）。すでに行った削除やコピーは元に戻りません。\n') bb_format='ERROR Stopped at line %s. Removed and copied items are not rolled back. Recheck the medium.\n' ;;
        'ERROR 消去前に処理を中止しました。\n') bb_format='ERROR Stopped before erasure.\n' ;;
        'INFO 旧 work/ はそのまま残ります。\n') bb_format='INFO Old work/ remains.\n' ;;
        'INFO 書き込み前に converted/ 内の既存音源も確認してください。\n') bb_format='INFO Review existing audio in converted/ before writing.\n' ;;
        'INFO 媒体は変更していません。\n') bb_format='INFO Medium unchanged.\n' ;;
        'INFO %s / プロファイル %s / 形式 %s\n') bb_format='INFO %s / profile %s / format %s\n' ;;
        '事前確認') bb_format='Preview' ;;
        '実行') bb_format='Run' ;;
        '内蔵') bb_format='Built-in' ;;
        '検査') bb_format='Inspect' ;;
        '保存前照合') bb_format='Verify' ;;
        'コピー') bb_format='Copy' ;;
        '保存名確認') bb_format='Check names' ;;
        '変換・コピー') bb_format='Encode or copy' ;;
        '形式') bb_format='format' ;;
        'ビットレート上限または不明') bb_format='bitrate over limit or unknown' ;;
        'チャンネル') bb_format='channels' ;;
        '周波数上限') bb_format='sample rate limit' ;;
        '深度上限') bb_format='bit depth limit' ;;
        '非可逆からロスレス') bb_format='lossy to lossless' ;;
        'MP3からAAC') bb_format='MP3 to AAC' ;;
        '条件外') bb_format='incompatible' ;;
        'WARN 削除済み %d件 / コピー照合済み %d件。媒体を再確認してください。\n') bb_format='WARN Removed %d / copies verified %d. Inspect the medium.\n' ;;
    esac
}
bb_text() { local bb_format; bb_translate "$1"; printf '%s' "$bb_format"; }
bb_print() { local bb_format; bb_translate "$1"; shift; printf "$bb_format" "$@"; }
bb_mode=${BOOMBOX_DETAIL:-normal}
bb_verbose() { [[ $bb_mode == verbose ]]; }
bb_detail() { bb_verbose || [[ $bb_mode != quiet && $1 -lt 5 ]]; }
bb_settings() {
    local phase=実行 name format
    if /usr/bin/jq -e .dry_run <<< "$1" >/dev/null; then phase=事前確認; fi
    name=$(/usr/bin/jq -r '.profile // empty' <<< "$1")
    format=$(/usr/bin/jq -r 'if .copy_only then "copy-only" else .format end' <<< "$1")
    [[ -n $name ]] || name=$(bb_text 内蔵)
    bb_print 'INFO %s / プロファイル %s / 形式 %s\n' "$(bb_text "$phase")" "$name" "$format"
    if bb_verbose; then
        /usr/bin/jq -r 'to_entries[] | select(.value != null) | "INFO \(.key) = \(.value|tojson)"' <<< "$1" >&2
    fi
}
bb_progress() {
    local bb_format
    [[ $bb_mode != quiet ]] || return 0
    if ! bb_verbose && (( $2 > 1 && $2 % 10 != 0 )) && [[ $2 != "$3" ]]; then return 0; fi
    case $1 in
        inspect) bb_translate 検査 ;;
        verify) bb_translate 保存前照合 ;;
        names) bb_translate 保存名確認 ;;
        copy) bb_translate コピー ;;
        convert) bb_translate 変換・コピー ;;
    esac
    printf 'INFO [%s/%s] %s\n' "$2" "$3" "$bb_format"
}
bb_keys=() bb_counts=() bb_categories=0
bb_exclude() {
    local i key="$1 $2"
    for ((i=0; i<bb_categories; i++)); do
        if [[ ${bb_keys[i]} == "$key" ]]; then bb_counts[i]=$((bb_counts[i]+1)); return; fi
    done
    bb_keys[bb_categories]=$key
    bb_counts[bb_categories]=1
    bb_categories=$((bb_categories+1))
}
bb_breakdown() {
    local i key bb_format
    for ((i=0; i<bb_categories; i++)); do
        key=${bb_keys[i]}
        case ${key%% *} in
            audio.format) bb_translate 形式 ;;
            audio.bitrate) bb_translate ビットレート上限または不明 ;;
            audio.downmix|audio.channels) bb_translate チャンネル ;;
            audio.rate) bb_translate 周波数上限 ;;
            audio.depth) bb_translate 深度上限 ;;
            convert.lossy_to_lossless) bb_translate 非可逆からロスレス ;;
            convert.mp3_to_aac) bb_translate MP3からAAC ;;
            *) bb_translate 条件外 ;;
        esac
        printf 'INFO [%s] %s × %d (%s)\n' "${key%% *}" "${key#* }" "${bb_counts[i]}" "$bb_format"
    done
}
bb_interrupted() {
    if (( erase_started )); then
        bb_print 'WARN 削除済み %d件 / コピー照合済み %d件。媒体を再確認してください。\n' "$deleted" "$copied" >&2
    fi
}
