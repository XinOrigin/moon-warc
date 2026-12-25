///|
struct DedupParams {
  dedup_method : String
  simhash_max_hamming : Int32
  minhash_threshold : Double
  keep : String
  preview_clusters : Int32
  max_documents : Int32
}

///|
struct DedupDuplicate {
  doc_index : Int32
  reason : String
  distance : Int32?
  similarity : Double?
}

///|
struct DedupCluster {
  cluster_id : String
  kept_index : Int32
  members : Array[Int32]
  duplicates : Array[DedupDuplicate]
}

///|
struct DedupMappingEntry {
  index : Int32
  record_id : String
  url : String
  content_sha256 : String
  kept : Bool
  reason : String
  cluster_id : String
  kept_record_id : String?
  distance : Int32?
  similarity : Double?
}

///|
struct DedupOutcome {
  params : DedupParams
  documents_in : Int32
  documents_kept : Int32
  documents_dropped : Int32
  dropped_exact : Int32
  dropped_simhash : Int32
  dropped_minhash : Int32
  clusters : Array[DedupCluster]
  mapping : Array[DedupMappingEntry]
  kept_indices : Array[Int32]
}

///|
fn dedup_params_from_options(opts : Options) -> DedupParams raise CliError {
  let dedup_method = opts.dedup_method.unwrap_or("hybrid")
  if !["exact", "simhash", "minhash", "hybrid"].contains(dedup_method) {
    raise Usage(
      "--method must be exact, simhash, minhash, or hybrid, got '\{dedup_method}'",
    )
  }
  let simhash_max_hamming = opts.simhash_max_hamming.unwrap_or(3)
  if simhash_max_hamming < 0 || simhash_max_hamming > 16 {
    raise Usage(
      "--simhash-max-hamming requires an integer in [0, 16], got '\{simhash_max_hamming}'",
    )
  }
  let minhash_threshold = opts.minhash_threshold.unwrap_or(0.8)
  if minhash_threshold.is_nan() ||
    minhash_threshold < 0.5 ||
    minhash_threshold > 1.0 {
    raise Usage(
      "--minhash-threshold requires a number in [0.5, 1], got '\{minhash_threshold}'",
    )
  }
  let keep = opts.keep.unwrap_or("first")
  if !["first", "longest", "highest_quality"].contains(keep) {
    raise Usage(
      "--keep must be first, longest, or highest_quality, got '\{keep}'",
    )
  }
  let preview_clusters = opts.preview_clusters.unwrap_or(20)
  if preview_clusters < 0 || preview_clusters > 100 {
    raise Usage(
      "--preview-clusters requires an integer in [0, 100], got '\{preview_clusters}'",
    )
  }
  let max_documents = opts.max_documents.unwrap_or(100000)
  if max_documents < 1 || max_documents > 1000000 {
    raise Usage(
      "--max-documents requires an integer in [1, 1000000], got '\{max_documents}'",
    )
  }
  {
    dedup_method,
    simhash_max_hamming,
    minhash_threshold,
    keep,
    preview_clusters,
    max_documents,
  }
}

///|
fn dedup_classify_duplicate(
  docs : Array[CorpusDoc],
  fps : Array[UInt64?],
  sigs : Array[@corpus.MinHashSignature],
  params : DedupParams,
  survivor : Int32,
  candidate : Int32,
  original_reason : String,
  original_dist : Int32?,
  original_sim : Double?,
) -> (String, Int32?, Double?) {
  let use_exact = params.dedup_method == "exact" ||
    params.dedup_method == "hybrid"
  let use_simhash = params.dedup_method == "simhash" ||
    params.dedup_method == "hybrid"
  let use_minhash = params.dedup_method == "minhash" ||
    params.dedup_method == "hybrid"
  if use_exact &&
    docs[candidate].content_sha256 == docs[survivor].content_sha256 {
    return ("exact", None, None)
  }
  if use_simhash {
    match (fps[survivor], fps[candidate]) {
      (Some(sfp), Some(mfp)) => {
        let d = @corpus.hamming_distance64(sfp, mfp)
        if d <= params.simhash_max_hamming {
          return ("simhash", Some(d), None)
        }
      }
      _ => ()
    }
  }
  if use_minhash &&
    !sigs[survivor].hashes.is_empty() &&
    !sigs[candidate].hashes.is_empty() {
    let s = @corpus.minhash_jaccard(sigs[survivor], sigs[candidate])
    if s >= params.minhash_threshold {
      return ("minhash", None, Some(s))
    }
  }
  match original_reason {
    "simhash" => ("simhash", original_dist, None)
    "minhash" => ("minhash", None, original_sim)
    _ => ("exact", None, None)
  }
}

///|
fn dedup_cluster_id(doc : CorpusDoc, index : Int32) -> String {
  let key = if doc.record_id.is_empty() {
    "index:" + index.to_string() + ":" + doc.content_sha256
  } else {
    doc.record_id
  }
  cluster_id_for(key)
}

///|
fn dedup_corpus_docs(
  docs : Array[CorpusDoc],
  params : DedupParams,
) -> DedupOutcome {
  let n = docs.length()
  let use_exact = params.dedup_method == "exact" ||
    params.dedup_method == "hybrid"
  let use_simhash = params.dedup_method == "simhash" ||
    params.dedup_method == "hybrid"
  let use_minhash = params.dedup_method == "minhash" ||
    params.dedup_method == "hybrid"
  let shas = docs.map(d => d.content_sha256)
  let fps : Array[UInt64?] = if use_simhash {
    docs.map(doc_simhash_fp)
  } else {
    docs.map(fn(_) { None })
  }
  let sigs : Array[@corpus.MinHashSignature] = if use_minhash {
    docs.map(d => @corpus.minhash_signature(d.text, num_perm=64, shingle_size=5))
  } else {
    docs.map(fn(_) { { hashes: [], } })
  }
  let exact_map : Map[String, Int32] = Map([])
  let simhash_index = @corpus.SimHashIndex::new(
    max_hamming=params.simhash_max_hamming,
  )
  let simhash_seed_fp : Array[UInt64?] = []
  let simhash_seed_cluster : Array[Int32] = []
  let minhash_index = @corpus.MinHashLshIndex::new(
    threshold=params.minhash_threshold,
    num_perm=64,
    bands=0,
  )
  let minhash_seed_sig : Array[@corpus.MinHashSignature] = []
  let minhash_seed_cluster : Array[Int32] = []
  let cluster_members : Array[Array[Int32]] = []
  let doc_cluster : Array[Int32] = docs.map(fn(_) { -1 })
  let match_reason : Array[String] = docs.map(fn(_) { "" })
  let match_dist : Array[Int32?] = docs.map(fn(_) { None })
  let match_sim : Array[Double?] = docs.map(fn(_) { None })
  for i in 0..<n {
    let mut matched = -1
    let mut reason = ""
    let mut dist : Int32? = None
    let mut sim : Double? = None
    if use_exact {
      match exact_map.get(shas[i]) {
        Some(c) => {
          matched = c
          reason = "exact"
        }
        None => ()
      }
    }
    if matched < 0 && use_simhash {
      match fps[i] {
        Some(fp) =>
          match simhash_index.find_near_duplicate(fp) {
            Some(j) => {
              matched = simhash_seed_cluster[j]
              reason = "simhash"
              match simhash_seed_fp[j] {
                Some(seed_fp) =>
                  dist = Some(@corpus.hamming_distance64(seed_fp, fp))
                None => ()
              }
            }
            None => ()
          }
        None => ()
      }
    }
    if matched < 0 && use_minhash && !sigs[i].hashes.is_empty() {
      match minhash_index.find_near_duplicate(sigs[i]) {
        Some(j) => {
          matched = minhash_seed_cluster[j]
          reason = "minhash"
          sim = Some(@corpus.minhash_jaccard(minhash_seed_sig[j], sigs[i]))
        }
        None => ()
      }
    }
    if matched >= 0 {
      cluster_members[matched].push(i)
      doc_cluster[i] = matched
      match_reason[i] = reason
      match_dist[i] = dist
      match_sim[i] = sim
    } else {
      let cid = cluster_members.length()
      cluster_members.push([i])
      doc_cluster[i] = cid
      match_reason[i] = "kept"
      if use_exact {
        exact_map[shas[i]] = cid
      }
      if use_simhash {
        let idx = simhash_index.insert_opt(fps[i])
        simhash_seed_fp.push(fps[i])
        simhash_seed_cluster.push(cid)
        ignore(idx)
      }
      if use_minhash {
        let idx = minhash_index.insert(sigs[i])
        minhash_seed_sig.push(sigs[i])
        minhash_seed_cluster.push(cid)
        ignore(idx)
      }
    }
  }
  let cluster_kept : Array[Int32] = []
  for cid in 0..<cluster_members.length() {
    let members = cluster_members[cid]
    let mut best = members[0]
    if params.keep == "longest" {
      for m in members {
        if docs[m].char_count > docs[best].char_count {
          best = m
        }
      }
    } else if params.keep == "highest_quality" {
      let score_of = fn(m : Int32) -> Double {
        let v = docs[m].quality_score
        if v.is_nan() {
          0.0
        } else {
          v
        }
      }
      let mut best_score = score_of(best)
      for m in members {
        let s = score_of(m)
        if s > best_score {
          best = m
          best_score = s
        }
      }
    }
    cluster_kept.push(best)
  }
  let is_kept : Array[Bool] = docs.map(fn(_) { false })
  for best in cluster_kept {
    is_kept[best] = true
  }
  let kept_indices : Array[Int32] = []
  for i in 0..<n {
    if is_kept[i] {
      kept_indices.push(i)
    }
  }
  let dup_reason : Array[String] = docs.map(fn(_) { "" })
  let dup_dist : Array[Int32?] = docs.map(fn(_) { None })
  let dup_sim : Array[Double?] = docs.map(fn(_) { None })
  let out_clusters : Array[DedupCluster] = []
  let mut dropped_exact = 0
  let mut dropped_simhash = 0
  let mut dropped_minhash = 0
  for cid in 0..<cluster_members.length() {
    let members = cluster_members[cid]
    let survivor = cluster_kept[cid]
    let duplicates : Array[DedupDuplicate] = []
    for m in members {
      if m == survivor {
        continue
      }
      let (reason, dist, sim) = dedup_classify_duplicate(
        docs,
        fps,
        sigs,
        params,
        survivor,
        m,
        match_reason[m],
        match_dist[m],
        match_sim[m],
      )
      dup_reason[m] = reason
      dup_dist[m] = dist
      dup_sim[m] = sim
      duplicates.push({ doc_index: m, reason, distance: dist, similarity: sim, })
      if reason == "exact" {
        dropped_exact += 1
      } else if reason == "simhash" {
        dropped_simhash += 1
      } else {
        dropped_minhash += 1
      }
    }
    out_clusters.push({
      cluster_id: dedup_cluster_id(docs[survivor], survivor),
      kept_index: survivor,
      members,
      duplicates,
    })
  }
  let mapping : Array[DedupMappingEntry] = []
  for i in 0..<n {
    let cid = doc_cluster[i]
    let survivor = cluster_kept[cid]
    let cluster_id = out_clusters[cid].cluster_id
    if i == survivor {
      mapping.push({
        index: i,
        record_id: docs[i].record_id,
        url: docs[i].url,
        content_sha256: docs[i].content_sha256,
        kept: true,
        reason: "kept",
        cluster_id,
        kept_record_id: None,
        distance: None,
        similarity: None,
      })
    } else {
      mapping.push({
        index: i,
        record_id: docs[i].record_id,
        url: docs[i].url,
        content_sha256: docs[i].content_sha256,
        kept: false,
        reason: dup_reason[i],
        cluster_id,
        kept_record_id: Some(docs[survivor].record_id),
        distance: dup_dist[i],
        similarity: dup_sim[i],
      })
    }
  }
  {
    params,
    documents_in: n,
    documents_kept: kept_indices.length(),
    documents_dropped: n - kept_indices.length(),
    dropped_exact,
    dropped_simhash,
    dropped_minhash,
    clusters: out_clusters,
    mapping,
    kept_indices,
  }
}

///|
fn dedup_doc_ref_json(doc : CorpusDoc) -> String {
  "{\"record_id\":" +
  q(doc.record_id) +
  ",\"url\":" +
  q(doc.url) +
  ",\"content_sha256\":" +
  q(doc.content_sha256) +
  "}"
}

///|
fn dedup_duplicate_json(d : DedupDuplicate, docs : Array[CorpusDoc]) -> String {
  let doc = docs[d.doc_index]
  let mut s = "{\"record_id\":" +
    q(doc.record_id) +
    ",\"url\":" +
    q(doc.url) +
    ",\"content_sha256\":" +
    q(doc.content_sha256) +
    ",\"reason\":" +
    q(d.reason)
  match d.distance {
    Some(v) => s += ",\"distance\":" + v.to_string()
    None => ()
  }
  match d.similarity {
    Some(v) => s += ",\"similarity\":" + jd(v)
    None => ()
  }
  s + "}"
}

///|
fn dedup_cluster_json(c : DedupCluster, docs : Array[CorpusDoc]) -> String {
  let dups = c.duplicates.map(d => dedup_duplicate_json(d, docs)).join(",")
  "{\"cluster_id\":" +
  q(c.cluster_id) +
  ",\"kept_document\":" +
  dedup_doc_ref_json(docs[c.kept_index]) +
  ",\"duplicates\":[" +
  dups +
  "],\"size\":" +
  c.members.length().to_string() +
  "}"
}

///|
fn dedup_mapping_json(e : DedupMappingEntry) -> String {
  let mut s = "{\"index\":" +
    e.index.to_string() +
    ",\"record_id\":" +
    q(e.record_id) +
    ",\"url\":" +
    q(e.url) +
    ",\"content_sha256\":" +
    q(e.content_sha256) +
    ",\"kept\":" +
    jbool(e.kept) +
    ",\"reason\":" +
    q(e.reason) +
    ",\"cluster_id\":" +
    q(e.cluster_id)
  match e.kept_record_id {
    Some(v) => s += ",\"kept_record_id\":" + q(v)
    None => ()
  }
  match e.distance {
    Some(v) => s += ",\"distance\":" + v.to_string()
    None => ()
  }
  match e.similarity {
    Some(v) => s += ",\"similarity\":" + jd(v)
    None => ()
  }
  s + "}"
}

///|
fn dedup_summary_prefix(
  outcome : DedupOutcome,
  input_path : String,
  output_path : String,
  report_path : String,
) -> String {
  "{\"schema\":\"moon-warc.dedup/1\",\"input\":" +
  q(input_path) +
  ",\"output\":" +
  q(output_path) +
  ",\"report\":" +
  q(report_path) +
  ",\"method\":" +
  q(outcome.params.dedup_method) +
  ",\"simhash_max_hamming\":" +
  outcome.params.simhash_max_hamming.to_string() +
  ",\"minhash_threshold\":" +
  jd(outcome.params.minhash_threshold) +
  ",\"keep\":" +
  q(outcome.params.keep) +
  ",\"documents_in\":" +
  outcome.documents_in.to_string() +
  ",\"documents_kept\":" +
  outcome.documents_kept.to_string() +
  ",\"documents_dropped\":" +
  outcome.documents_dropped.to_string() +
  ",\"dropped\":{\"exact\":" +
  outcome.dropped_exact.to_string() +
  ",\"simhash\":" +
  outcome.dropped_simhash.to_string() +
  ",\"minhash\":" +
  outcome.dropped_minhash.to_string() +
  "}"
}

///|
fn dedup_report_json(
  outcome : DedupOutcome,
  docs : Array[CorpusDoc],
  input_path : String,
  output_path : String,
  report_path : String,
) -> String {
  let clusters = outcome.clusters
    .map(c => dedup_cluster_json(c, docs))
    .join(",")
  let mapping = outcome.mapping.map(dedup_mapping_json).join(",")
  dedup_summary_prefix(outcome, input_path, output_path, report_path) +
  ",\"clusters\":[" +
  clusters +
  "],\"clusters_truncated\":false,\"mapping\":[" +
  mapping +
  "]}"
}

///|
fn dedup_cluster_preview_json(
  c : DedupCluster,
  docs : Array[CorpusDoc],
  budget : Int32,
) -> (String, Bool) {
  let full = dedup_cluster_json(c, docs)
  if utf8_len(full) <= budget {
    return (full, false)
  }
  let head = "{\"cluster_id\":" +
    q(c.cluster_id) +
    ",\"kept_document\":" +
    dedup_doc_ref_json(docs[c.kept_index]) +
    ",\"duplicates\":["
  let tail = "],\"size\":" + c.members.length().to_string() + "}"
  let mut room = budget - utf8_len(head) - utf8_len(tail)
  let dups : Array[String] = []
  for d in c.duplicates {
    let dj = dedup_duplicate_json(d, docs)
    let need = utf8_len(dj) + (if dups.is_empty() { 0 } else { 1 })
    if need > room {
      break
    }
    dups.push(dj)
    room -= need
  }
  (head + dups.join(",") + tail, dups.length() < c.duplicates.length())
}

///|
fn dedup_preview_json(
  outcome : DedupOutcome,
  docs : Array[CorpusDoc],
  input_path : String,
  output_path : String,
  report_path : String,
  preview_clusters : Int32,
) -> String {
  let prefix = dedup_summary_prefix(
      outcome, input_path, output_path, report_path,
    ) +
    ",\"clusters\":["
  let suffix = "],\"clusters_truncated\":"
  let total = outcome.clusters.length()
  let limit = preview_clusters.min(total).max(0)
  let budget = 262144 - utf8_len(prefix) - utf8_len(suffix) - 8
  let clusters : Array[String] = []
  let mut used = 0
  let mut truncated = limit < total
  for i in 0..<limit {
    let sep = if clusters.is_empty() { 0 } else { 1 }
    let remaining = budget - used - sep
    if remaining <= 0 {
      truncated = true
      break
    }
    let (cj, cut) = dedup_cluster_preview_json(
      outcome.clusters[i],
      docs,
      remaining,
    )
    let cj_len = utf8_len(cj)
    if cj_len > remaining {
      truncated = true
      break
    }
    clusters.push(cj)
    used += sep + cj_len
    if cut {
      truncated = true
      break
    }
  }
  prefix + clusters.join(",") + suffix + jbool(truncated) + "}"
}

///|
fn dedup_text(outcome : DedupOutcome) -> String {
  "Dedup method: \{outcome.params.dedup_method}\nDocuments in: \{outcome.documents_in}\nKept: \{outcome.documents_kept}\nDropped: \{outcome.documents_dropped} (exact=\{outcome.dropped_exact} simhash=\{outcome.dropped_simhash} minhash=\{outcome.dropped_minhash})\nClusters: \{outcome.clusters.length()}"
}

///|
async fn cmd_dedup(path : String, opts : Options) -> Int32 raise CliError {
  let params = dedup_params_from_options(opts)
  let out_path = require_output(opts, "dedup requires -o <out.jsonl>")
  let report_path = match opts.report {
    Some(p) if !p.is_empty() => p
    _ => raise Usage("dedup requires --report <report.json>")
  }
  let docs = load_corpus_docs(path) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  if docs.length() > params.max_documents {
    return report_data_error(
      opts.json,
      "corpus has \{docs.length()} documents, exceeding --max-documents \{params.max_documents}",
    )
  }
  let outcome = dedup_corpus_docs(docs, params)
  let kept_lines = outcome.kept_indices.map(i => docs[i].line).join("\n")
  let kept_text = if kept_lines.is_empty() { "" } else { kept_lines + "\n" }
  write_file_bytes(out_path, @utf8.encode(kept_text))
  let report_json = dedup_report_json(
    outcome, docs, path, out_path, report_path,
  )
  write_file_bytes(report_path, @utf8.encode(report_json + "\n"))
  if opts.json {
    println(
      dedup_preview_json(
        outcome,
        docs,
        path,
        out_path,
        report_path,
        params.preview_clusters,
      ),
    )
  } else {
    println(dedup_text(outcome))
  }
  0
}
