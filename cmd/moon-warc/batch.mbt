///|
enum PathKind {
  PathFile
  PathDir
  PathOther
}

///|
fn join_path(dir : String, name : String) -> String {
  if dir.is_empty() {
    return name
  }
  let last = dir[dir.length() - 1]
  if last == '/' || last == '\\' {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
fn is_archive_filename(name : String) -> Bool {
  let lower = name.to_lower()
  lower.has_suffix(".warc") ||
  lower.has_suffix(".warc.gz") ||
  lower.has_suffix(".wacz")
}

///|
async fn collect_archives_in_dir(
  dir : String,
  out : Array[String],
) -> Unit raise CliError {
  let names = list_dir(dir)
  for name in names {
    if name.is_empty() || name.has_prefix(".") {
      continue
    }
    let child = join_path(dir, name)
    match path_kind(child, follow_symlink=false) {
      PathDir => collect_archives_in_dir(child, out)
      PathFile => if is_archive_filename(name) { out.push(child) }
      PathOther =>
        match path_kind(child, follow_symlink=true) {
          PathFile => if is_archive_filename(name) { out.push(child) }
          _ => ()
        }
    }
  }
}

///|
async fn expand_inputs(paths : Array[String]) -> Array[String] raise CliError {
  let out : Array[String] = []
  for path in paths {
    let kind = path_kind(path) catch { _ => PathOther }
    match kind {
      PathDir => {
        let before = out.length()
        collect_archives_in_dir(path, out)
        if out.length() == before {
          raise Usage(
            "no archive files (.warc, .warc.gz, .wacz) found in directory '" +
            path +
            "'",
          )
        }
      }
      _ => out.push(path)
    }
  }
  out
}

///|
async fn is_batch_inputs(paths : Array[String]) -> Bool raise CliError {
  if paths.length() > 1 {
    return true
  }
  if paths.length() == 1 {
    match path_kind(paths[0]) {
      PathDir => true
      _ => false
    }
  } else {
    false
  }
}
