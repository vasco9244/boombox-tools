#!/usr/bin/ruby
# An offline GitHub API double. Git tree/commit/ref updates use a real bare Git.
require "json"
require "digest"
require "open3"
require "fileutils"
require "tmpdir"

state = File.expand_path("../service", File.dirname($PROGRAM_NAME))
store = File.join(state, "database.json")
database = JSON.parse(File.read(store))
def field(args, name)
  args.find { |s| s.start_with?("#{name}=") }.split("=", 2).last
end
def option(args, flag)
  args.fetch(args.index(flag) + 1)
end
def run(*cmd, input: "")
  out, err, status = Open3.capture3(*cmd, stdin_data: input)
  abort err unless status.success?
  out.strip
end
git = ["git", "--git-dir=#{state}/tap.git"]
# Faults are confined to the temporary bare repository and synthetic decision.
def boundary(state, git, step)
  return unless File.exist?("#{state}/fault")
  which, event = File.read("#{state}/fault").split
  return unless which == step
  case event
  when "retag"
    run(*git, "update-ref", "refs/tags/v1.3.0", File.read("#{state}/other").strip)
  when "remove"
    path = File.read("#{state}/decision").strip
    abort unless path.start_with?(File.dirname(state) + "/input-boombox-tools-1.3.0-a/stage/export-decisions/")
    File.rename(path, path + ".held")
  when "tomorrow"
    File.write("#{state}/tomorrow", "1")
  else abort "unknown fault"
  end
  File.delete("#{state}/fault")
end
File.open("#{state}/calls", "a") { |f| f.puts File.basename($PROGRAM_NAME) }
if File.basename($PROGRAM_NAME) == "curl"
  abort "credential or proxy in anonymous client" unless (ENV.keys - %w[HOME PATH __CF_USER_TEXT_ENCODING]).empty?
  abort unless ARGV.first == "-q" && option(ARGV, "--proto-redir") == "=https"
  if (source = ARGV.last.match(%r{\Ahttps://github\.com/vasco9244/boombox-tools/archive/refs/tags/(boombox-tools-)?(v[\d.]+)\.tar\.gz\z}))
    entry = database["boombox-tools-#{source[2]}"]
    abort if source[1] && (!entry || entry["draft"] || File.exist?("#{state}/source-unavailable"))
    target = source[1] ? entry.fetch("target_commitish") : run(*git, "rev-parse", "refs/tags/#{source[2]}^{commit}")
    args = ["archive", "--format=tar.gz", "--prefix=project/", "--output=#{option(ARGV, "--output")}", target]
    args << "README.md" if source[1] && File.exist?("#{state}/source-short")
    run(*git, *args)
    exit
  end
  match = ARGV.last.match(%r{\Ahttps://github\.com/vasco9244/boombox-tools/releases/download/([^/]+)/([^/]+)\z}) or abort
  tag, name = match.captures
  abort unless database.fetch(tag).fetch("draft") == false
  abort if File.exist?("#{state}/unavailable")
  target = option(ARGV, "--output")
  FileUtils.cp("#{state}/#{tag}/#{name}", target)
  File.write(target, "modified") if File.exist?("#{state}/changed")
  File.open("#{state}/downloads", "a") { |f| f.puts "#{tag}/#{name}" }
  exit
end
if ARGV.first == "release"
  abort unless ARGV[1] == "upload" && option(ARGV, "--repo") == "github.com/vasco9244/boombox-tools"
  tag, file = ARGV[2], ARGV[3]
  release = database.fetch(tag)
  name = File.basename(file)
  dest = "#{state}/#{tag}/#{name}"
  abort unless release.fetch("draft") && !File.exist?(dest) && !ARGV.include?("--clobber")
  abort if File.exist?("#{state}/pause-#{name}")
  FileUtils.cp(file, dest)
  File.open("#{state}/uploads", "a") { |f| f.puts name }
  boundary(state, git, name.end_with?("-arm64.tar.gz") ? "raw" : name == "SHA256SUMS" ? "sums" : "bottle")
  exit
end
abort unless ARGV.shift(3) == %w[api --hostname github.com]
full = ARGV.shift
path = full.delete_prefix("repos/vasco9244/boombox-tools")
abort if path == full
# gh implicitly selects POST for fields or a body, unless a method is explicit.
implicit_method = (ARGV & %w[-f -F --input]).empty? ? "GET" : "POST"
method = ARGV.include?("-X") ? option(ARGV, "-X") : implicit_method
body = JSON.parse(File.read(option(ARGV, "--input"))) if ARGV.include?("--input")
reply = case [method, path]
when ["GET", ""]
  {full_name: "vasco9244/boombox-tools", private: File.exist?("#{state}/private"), fork: false, default_branch: "main"}
when ["GET", "/git/ref/heads/main"]
  {object: {type: "commit", sha: run(*git, "rev-parse", "main")}}
when ["GET", "/immutable-releases"]
  boundary(state, git, "immutable")
  {enabled: !File.exist?("#{state}/mutable")}
when ["GET", "/releases?per_page=100"]
  abort unless ARGV.include?("--paginate") && ARGV.include?("--slurp")
  [database.values]
when ["GET", "/releases/latest"]
  abort if File.exist?("#{state}/wrong-latest")
  database.fetch(File.read("#{state}/latest"))
when ["POST", "/releases"]
  abort unless field(ARGV, "make_latest") == "false"
  tag = field(ARGV, "tag_name")
  abort if database.key?(tag) || field(ARGV, "draft") != "true"
  Dir.mkdir("#{state}/#{tag}")
  database[tag] = { "tag_name" => tag, "id" => database.length+1, "draft" => true, "immutable" => false,
     "target_commitish" => field(ARGV, "target_commitish"), "prerelease" => false,
     "name" => field(ARGV, "name"), "body" => field(ARGV, "body").force_encoding("UTF-8") }
when ["POST", "/git/trees"]
  File.write("#{state}/sent-tree", "1")
  abort unless body["tree"].size == 1
  entry = body["tree"].first
  abort unless entry["mode"] == "100644" && entry["type"] == "blob" && entry["path"].match?(%r{\AFormula/boombox-tools\.rb\z})
  Dir.mktmpdir(nil, state) do |dir|
    ENV["GIT_INDEX_FILE"] = "#{dir}/index"
    run(*git, "read-tree", body["base_tree"])
    blob = run(*git, "hash-object", "-w", "--stdin", input: entry["content"])
    run(*git, "update-index", "--add", "--cacheinfo", "100644", blob, entry["path"])
    {sha: run(*git, "write-tree")}
  end
when ["POST", "/git/commits"]
  boundary(state, git, "commit")
  abort unless body["parents"].size == 1
  %w[AUTHOR COMMITTER].each do |role|
    ENV["GIT_#{role}_NAME"] = body.fetch(role.downcase).fetch("name")
    ENV["GIT_#{role}_EMAIL"] = body.fetch(role.downcase).fetch("email")
  end
  {sha: run(*git, "commit-tree", body["tree"], "-p", body["parents"].first, "-m", body["message"])}
when ["PATCH", "/git/refs/heads/main"]
  abort unless field(ARGV, "force") == "false"
  old = run(*git, "rev-parse", "main")
  new_sha = field(ARGV, "sha")
  abort if File.exist?("#{state}/race")
  run(*git, "merge-base", "--is-ancestor", old, new_sha)
  run(*git, "update-ref", "refs/heads/main", new_sha, old)
  abort if File.exist?("#{state}/lost-ack")
  {object: {sha: new_sha}}
else
  if method == "GET" && path.start_with?("/git/ref/tags/")
    abort if File.exist?("#{state}/no-tag-api")
    ref = path.delete_prefix("/git/").sub("ref/", "refs/")
    point = run(*git, "rev-parse", "--verify", ref)
    {ref: ref, object: {type: run(*git, "cat-file", "-t", point), sha: point}}
  elsif method == "GET" && path.start_with?("/git/tags/")
    sha = path.split("/").last
    text = run(*git, "cat-file", "tag", sha)
    {sha: sha, tag: text[/^tag (.+)$/,1], object: {type: text[/^type (.+)$/,1], sha: text[/^object (.+)$/,1]}}
  elsif method == "GET" && path.start_with?("/git/matching-refs/tags/")
    tag = path.split("/").last
    entry = database[tag]
    if entry && !entry["draft"]
      [{ref: "refs/tags/#{tag}", object: {type: "commit", sha: entry["target_commitish"]}}]
    elsif File.exist?("#{state}/orphan-tag") || (File.exist?("#{state}/late-tag") && File.exist?("#{state}/#{tag}/SHA256SUMS"))
      [{ref: "refs/tags/#{tag}", object: {type: "commit", sha: "0"*40}}]
    else
      []
    end
  elsif (match = path.match(%r{\A/releases/(\d+)(/assets\?per_page=100)?\z}))
    entry = database.values.find { |r| r["id"] == match[1].to_i } or abort
    if method == "GET" && match[2]
      list = Dir["#{state}/#{entry.fetch("tag_name")}/*"].map do |file|
        label = File.exist?("#{state}/extra-label") ? "unreviewed label" : nil
        {name: File.basename(file), label: label, state: "uploaded", digest: "sha256:#{Digest::SHA256.file(file).hexdigest}"}
      end
      [list]
    elsif method == "GET" && !match[2]
      entry
    elsif method == "PATCH" && !match[2] && entry["draft"] && field(ARGV, "draft") == "false"
      abort unless field(ARGV, "make_latest") == "true"
      File.write("#{state}/latest", entry.fetch("tag_name"))
      entry["draft"] = false
      entry["immutable"] = true
      entry
    else
      abort "unexpected release request"
    end
  else
    abort "unexpected #{method} #{path}"
  end
end
File.write(store, JSON.generate(database))
puts JSON.generate(reply)
