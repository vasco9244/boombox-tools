# For these prebuilt, non-relocating kegs Homebrew does not need the packager's
# prefix or tap checkout. It sets source.path and tap_git_head on the recipient.
select(.built_as_bottle == true and .arch == "arm64" and .source.versions.stable == $v and
       (.source.versions | (has("version_scheme") | not) or .version_scheme == 0) and
       .source.tap == $tap and .source.spec == "stable" and
       .changed_files == [] and .linkage_files == [] and .binary_relocation_files == [] and
       (.padded_prefix != true) and (.homebrew_version | test("^[0-9]+(\\.[0-9]+)+$")) and
       (.runtime_dependencies | type=="array" and all(
          (.full_name | test("^[a-z0-9][a-z0-9@+._-]*$")) and
          ([.version,.pkg_version] | all(type=="string" and test("^[a-zA-Z0-9+.,_-]+$"))) and
          ([.revision,.bottle_rebuild,.compatibility_version] | all(.==null or type=="number")) and
          (.declared_directly|type=="boolean")))) |
{homebrew_version,built_as_bottle,arch,changed_files,linkage_files,binary_relocation_files,
 runtime_dependencies:[.runtime_dependencies[] | {full_name,version,pkg_version,revision,bottle_rebuild,declared_directly,compatibility_version} | with_entries(select(.value != null))],
 source:{tap:$tap,spec:"stable",versions:{stable:$v,version_scheme:0}}}
