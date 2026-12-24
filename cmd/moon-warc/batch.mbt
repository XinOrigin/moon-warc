///|
enum PathKind {
  PathFile
  PathDir
  PathOther
}

///|
fn join_path(dir : String, name : String) -> String {
  if dir.is_empty() || dir.has_suffix("/") || dir.has_suffix("\\") {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
fn is_archive_filename(name : String) -> Bool {
  [".warc", ".warc.gz", ".wacz"].iter().any(s => name.to_lower().has_suffix(s))
}

///|
async fn collect_archives_in_dir(
  a : (String, Array[String]),
) -> Unit raise CliError {
  let (dir, out) = a
  for name in list_dir(dir) {
    if name.is_empty() || name.has_prefix(".") {
      continue
    }
    let child = join_path(dir, name)
    let kind = pkind(child, follow=false)
    if kind is PathDir {
      collect_archives_in_dir((child, out))
    } else if (kind is PathFile || pkind(child, follow=true) is PathFile) &&
      is_archive_filename(name) {
      out.push(child)
    }
  }
}

///|
async fn expand_inputs(paths : Array[String]) -> Array[String] raise CliError {
  let out : Array[String] = []
  for path in paths {
    let kind = pkind(path) catch { _ => PathOther }
    if kind is PathDir {
      let before = out.length()
      collect_archives_in_dir((path, out))
      if out.length() == before {
        raise Usage(
          "no archive files (.warc, .warc.gz, .wacz) found in directory '\{path}'",
        )
      }
    } else {
      out.push(path)
    }
  }
  out
}

///|
async fn is_batch_inputs(paths : Array[String]) -> Bool raise CliError {
  paths.length() > 1 || (paths.length() == 1 && pkind(paths[0]) is PathDir)
}
