# A checklist and consistency check. No classification is inferred from code.
def fields:
  {scope:"配布方法・公開範囲・無償での一般入手", features:"対象機能・利用経路",
   algorithms:"独自暗号の有無", encryption:"暗号化・復号・用途", api:"暗号API・ハッシュの目的",
   network:"通信・外部コマンド", tests:"配布する自己診断・試験機能",
   dependencies:"外部依存・同梱物", sbom:"部品表と配布物の照合",
   license:"ライセンス・再配布条件", correspondence:"対応ソース・ビルド手順・バイナリの同一性",
   previous:"前回の判定・製品との差分", changes:"再判定の条件", risks:"残るリスク"};
def rulings:
  {japan:"日本・外為法と外国為令", known:"既に公知の範囲", initial:"初回の外部送信と公知化",
   program:"対応ソース公開後のプログラム", classification:"該非判定の実施又は省略根拠",
   catchall:"補完的規制", sanctions:"経済制裁・相手先・用途",
   ear:"米国・適用範囲", publication:"公表と暗号ソース・実行形式",
   crypto:"暗号機能・非標準暗号・通知条件", github:"配布先の貿易管理条件"};
def obligations:
  {jp_license:"日本の許可", jp_notice:"日本の届出・報告", us_license:"米国の許可",
   us_notice:"米国の暗号通知", us_report:"米国の報告"};
def sources:
  {act:["外為法25条等","https://laws.e-gov.go.jp/law/324AC0000000228"],
   order:["外国為令17条・別表","https://laws.e-gov.go.jp/law/355CO0000000260"],
   exception:["貿易関係貿易外取引等に関する省令9条2項9号イ・ニ・ホ","https://laws.e-gov.go.jp/law/410M50000400008"],
   guidance:["経産省 機微技術管理ガイダンス・特例先行の説明","https://www.meti.go.jp/policy/anpo/law_document/tutatu/t07sonota/t07sonota_jishukanri03.pdf"],
   catchall:["経産省 補完的輸出規制","https://www.meti.go.jp/policy/anpo/catchall.html"],
   sanctions:["財務省 経済制裁","https://www.mof.go.jp/policy/international_policy/gaitame_kawase/gaitame/economic_sanctions/list.html"],
   scope:["15 CFR §§734.3, 734.7, 734.17","https://www.bis.gov/regulations/ear/734"],
   encryption:["15 CFR §742.15(b)","https://www.bis.gov/regulations/ear/742"],
   reporting:["15 CFR §740.17","https://www.bis.gov/regulations/ear/740"],
   ofac:["米国財務省 制裁プログラム","https://ofac.treasury.gov/sanctions-programs-and-country-information"],
   github:["GitHub 貿易管理方針","https://docs.github.com/en/site-policy/other-site-policies/github-and-trade-controls"]};
def marker: "bb-private-" + "trade-v1";
def draft:
  {private_record:marker, product:"Boombox Tools", version:.version, commit:.source_commit,
   kind:(if .version|endswith("-dev") then "暫定" else "正式候補" end),
   raw_sha256,bottle_sha256,formula_sha256,
   status:"要追加確認",reviewer:"",reviewed_at:null,confirmed:false,
   free_public:false,source_and_build_publication:false,
   facts:(fields|map_values("")), findings:(rulings|map_values({decision:"要追加確認",reason:""})),
   procedures:(obligations|map_values({status:"要追加確認",reason:"",evidence:""})),
   references:(sources|map_values({provision:.[0],url:.[1],checked_on:null})),
   open_items:["未審査"], conclusion:""};
def filled: type=="string" and test("[^\\s　]") and
  (test("^[\\s　]*(未確定|未確認|未記入|要追加確認|未審査|TBD|TODO|[-?]+)[\\s　]*$";"i")|not);
def sha: type=="string" and test("^[a-f0-9]{64}$");
def complete($s;$now):
  . as $r |
  .private_record==marker and .product=="Boombox Tools" and .kind=="正式候補" and
  (.commit|type=="string" and test("^[a-f0-9]{40}$")) and
  .version==($s.tag|ltrimstr("boombox-tools-v")) and .commit==$s.source_commit and
  .raw_sha256==$s.raw_sha256 and .bottle_sha256==$s.bottle_sha256 and .formula_sha256==$s.formula_sha256 and
  ([.raw_sha256,.bottle_sha256,.formula_sha256]|all(sha)) and
  .status=="確認完了" and .confirmed==true and (.reviewer|filled) and
  (.reviewed_at|fromdateiso8601) <= $now and
  (.reviewed_at|fromdateiso8601|todateiso8601)==.reviewed_at and
  .reviewed_at[0:10]==($now|todateiso8601|.[0:10]) and
  .free_public==true and .source_and_build_publication==true and .open_items==[] and (.conclusion|filled) and
  (.facts|keys)==(fields|keys) and all(.facts[];filled) and
  (.findings|keys)==(rulings|keys) and all(.findings[];
    (.decision|IN("規制非該当","公知特例による許可不要","規制適用対象外","許可取得済","該非判定省略","確認済","適用なし")) and (.reason|filled)) and
  (.findings.japan.decision|IN("規制非該当","公知特例による許可不要","規制適用対象外","許可取得済")) and
  (.findings.ear.decision|IN("規制非該当","規制適用対象外","許可取得済","確認済")) and
  (.findings.classification.decision|IN("確認済","該非判定省略","適用なし")) and
  (if .findings.japan.decision=="公知特例による許可不要" then
     .findings.initial.decision=="公知特例による許可不要" and .findings.program.decision=="公知特例による許可不要"
   else .findings.classification.decision!="該非判定省略" end) and
  (.procedures|keys)==(obligations|keys) and all(.procedures[];
    (.reason|filled) and (.status=="不要" or (.status=="完了" and (.evidence|filled)))) and
  (.findings.japan.decision!="許可取得済" or .procedures.jp_license.status=="完了") and
  (.findings.ear.decision!="許可取得済" or .procedures.us_license.status=="完了") and
  (.references|type=="object") and all(sources|keys[]; . as $k |
    $r.references[$k] as $ref | ($ref.url|type=="string") and
    ($ref.url|startswith((sources[$k][1]|split("/")[0:3]|join("/"))+"/"))) and
  all(.references[]; .checked_on==$r.reviewed_at[0:10] and (.provision|filled) and
      (.url|test("^https://[a-zA-Z0-9.-]+/[^\\s]+$")));
def markdown:
  . as $r |
  "# 輸出管理・公知特例の適用確認（非公開）", "<!-- \(marker) -->", "",
  "\(.product) \(.version)　\(.kind)　\(.status)", "",
  (if .kind=="暫定" then "正式版の対象コミット・原本・最終bottle・Formulaは未確定。以下は開発版の照合値。","" else empty end),
  "- コミット　\(.commit)", "- 原本 SHA-256　\(.raw_sha256)", "- bottle SHA-256　\(.bottle_sha256)",
  "- Formula SHA-256　\(.formula_sha256)", "- 判定者　\(.reviewer)　\(.reviewed_at)　\(if .confirmed then "確認済み" else "未承認" end)",
  "- 無償一般配布　\(if .free_public then "確認済み" else "未確認" end)　対応ソースとビルド手順の公開条件　\(if .source_and_build_publication then "確認済み" else "未確認" end)",
  "", "## 技術・配布", (fields|to_entries[]|"- \(.value)　\($r.facts[.key])"),
  "", "## 制度別の判断", (rulings|to_entries[]|$r.findings[.key] as $x|"- \(.value) 【\($x.decision)】\($x.reason)"),
  "", "## 必要な手続", (obligations|to_entries[]|$r.procedures[.key] as $x|"- \(.value) 【\($x.status)】\($x.reason) \($x.evidence)"),
  "", "## 参照資料", (.references[]|"- \(.checked_on) [\(.provision)](\(.url))"),
  "", "## 未確認事項", (if .open_items==[] then "なし" else .open_items[]|"- \(.)" end),
  "", "## 総合判定", .conclusion;
if $mode=="draft" then draft
elif $mode=="markdown" then markdown
elif $mode=="validate" then length==1 and ($subject|length)==1 and (.[0]|complete($subject[0];now))
else error("unknown mode") end
