///|
struct QualityExample {
  url : String
  title : String?
  language : String
  quality_score : Double
  char_count : Int32
}

///|
struct QualityReport {
  file : String
  documents : Int32
  total_chars : Int64
  total_words : Int64
  avg_chars : Double
  median_chars : Double
  min_chars : Int32
  max_chars : Int32
  avg_words : Double
  quality_mean : Double
  quality_p50 : Double
  quality_p90 : Double
  languages : Array[(String, Int32)]
  domains : Array[(String, Int32)]
  histogram : Array[Int32]
  duplicates_exact : Int32
  duplicates_simhash : Int32
  duplicates_minhash : Int32
  avg_alpha_ratio : Double
  avg_duplicate_line_ratio : Double
  avg_unique_token_ratio : Double
  link_density : Double?
  encoding : String
  warnings : Array[String]
  examples : Array[QualityExample]
}

///|
fn sanitize_score(v : Double) -> Double {
  if v.is_nan() || v.is_inf() {
    0.0
  } else {
    v.max(0.0).min(1.0)
  }
}

///|
fn sanitize_ratio(v : Double) -> Double {
  if v.is_nan() || v.is_inf() {
    0.0
  } else {
    v
  }
}

///|
fn quality_params_from_options(opts : Options) -> (Int32, Int32) raise CliError {
  let preview = opts.preview_examples.unwrap_or(5)
  if preview < 0 || preview > 20 {
    raise Usage(
      "--preview-examples requires an integer in [0, 20], got '\{preview}'",
    )
  }
  let max_docs = opts.max_documents.unwrap_or(100000)
  if max_docs < 1 || max_docs > 1000000 {
    raise Usage(
      "--max-documents requires an integer in [1, 1000000], got '\{max_docs}'",
    )
  }
  (preview, max_docs)
}

///|
fn analyze_quality_docs(
  docs : Array[CorpusDoc],
  file : String,
  preview_examples : Int32,
) -> QualityReport {
  let n = docs.length()
  let mut total_chars = 0L
  let mut total_words = 0L
  let mut min_chars = 0
  let mut max_chars = 0
  let mut sum_alpha = 0.0
  let mut sum_dup_line = 0.0
  let mut sum_unique_tok = 0.0
  let mut sum_quality = 0.0
  let mut total_links = 0L
  let mut has_links = false
  let char_vals : Array[Double] = []
  let score_vals : Array[Double] = []
  let lang_counts : Map[String, Int32] = Map([])
  let domain_counts : Map[String, Int32] = Map([])
  let histogram : Array[Int32] = [0, 0, 0, 0, 0]
  for i, doc in docs {
    total_chars += doc.char_count.to_int64()
    total_words += doc.word_count.to_int64()
    if i == 0 || doc.char_count < min_chars {
      min_chars = doc.char_count
    }
    if i == 0 || doc.char_count > max_chars {
      max_chars = doc.char_count
    }
    sum_alpha += sanitize_ratio(doc.alpha_ratio)
    sum_dup_line += sanitize_ratio(doc.duplicate_line_ratio)
    sum_unique_tok += sanitize_ratio(doc.unique_token_ratio)
    let score = sanitize_score(doc.quality_score)
    sum_quality += score
    char_vals.push(doc.char_count.to_double())
    score_vals.push(score)
    let bucket = (score * 5.0).to_int().max(0).min(4)
    histogram[bucket] += 1
    let lang = if doc.language.is_empty() { "unknown" } else { doc.language }
    lang_counts[lang] = lang_counts.get(lang).unwrap_or(0) + 1
    let dom = domain_of_url(doc.url)
    domain_counts[dom] = domain_counts.get(dom).unwrap_or(0) + 1
    match doc.link_count {
      Some(lc) => {
        has_links = true
        total_links += lc.to_int64()
      }
      None => ()
    }
  }
  char_vals.sort_by(fn(a, b) { a.compare(b) })
  score_vals.sort_by(fn(a, b) { a.compare(b) })
  let nd = n.to_double()
  let avg_chars = if n > 0 { total_chars.to_double() / nd } else { 0.0 }
  let avg_words = if n > 0 { total_words.to_double() / nd } else { 0.0 }
  let median_chars = percentile_sorted(char_vals, 0.5)
  let quality_mean = if n > 0 { sum_quality / nd } else { 0.0 }
  let quality_p50 = percentile_sorted(score_vals, 0.5)
  let quality_p90 = percentile_sorted(score_vals, 0.9)
  let lang_keys : Array[String] = []
  for k, _ in lang_counts {
    lang_keys.push(k)
  }
  lang_keys.sort_by(fn(a, b) { a.lexical_compare(b) })
  let languages = lang_keys.map(k => (k, lang_counts[k]))
  let domain_pairs : Array[(String, Int32)] = []
  for k, v in domain_counts {
    domain_pairs.push((k, v))
  }
  domain_pairs.sort_by(fn(a, b) {
    let c = b.1.compare(a.1)
    if c != 0 {
      c
    } else {
      a.0.lexical_compare(b.0)
    }
  })
  let domains = if domain_pairs.length() > 10 {
    domain_pairs[:10].to_owned()
  } else {
    domain_pairs
  }
  let exact_seen : Map[String, Bool] = Map([])
  let mut exact_dups = 0
  let simhash_index = @corpus.SimHashIndex::new(max_hamming=3)
  let mut simhash_near = 0
  let minhash_index = @corpus.MinHashLshIndex::new(
    threshold=0.8,
    num_perm=64,
    bands=0,
  )
  let mut minhash_near = 0
  for doc in docs {
    let sha = doc.content_sha256
    if exact_seen.contains(sha) {
      exact_dups += 1
    } else {
      exact_seen[sha] = true
    }
    match doc_simhash_fp(doc) {
      Some(fp) => {
        if simhash_index.find_near_duplicate(fp) is Some(_) {
          simhash_near += 1
        }
        ignore(simhash_index.insert(fp))
      }
      None => ()
    }
    let sig = @corpus.minhash_signature(doc.text, num_perm=64, shingle_size=5)
    if !sig.hashes.is_empty() {
      if minhash_index.find_near_duplicate(sig) is Some(_) {
        minhash_near += 1
      }
      ignore(minhash_index.insert(sig))
    }
  }
  let link_density = if has_links {
    if total_words > 0L {
      Some(total_links.to_double() / total_words.to_double())
    } else {
      Some(0.0)
    }
  } else {
    None
  }
  let warnings : Array[String] = if n == 0 {
    ["corpus contains no documents"]
  } else {
    []
  }
  let examples : Array[QualityExample] = []
  let limit = preview_examples.min(n).max(0)
  for i in 0..<limit {
    let doc = docs[i]
    examples.push({
      url: doc.url,
      title: doc.title,
      language: if doc.language.is_empty() {
        "unknown"
      } else {
        doc.language
      },
      quality_score: sanitize_score(doc.quality_score),
      char_count: doc.char_count,
    })
  }
  {
    file,
    documents: n,
    total_chars,
    total_words,
    avg_chars,
    median_chars,
    min_chars,
    max_chars,
    avg_words,
    quality_mean,
    quality_p50,
    quality_p90,
    languages,
    domains,
    histogram,
    duplicates_exact: exact_dups,
    duplicates_simhash: simhash_near,
    duplicates_minhash: minhash_near,
    avg_alpha_ratio: if n > 0 {
      sum_alpha / nd
    } else {
      0.0
    },
    avg_duplicate_line_ratio: if n > 0 {
      sum_dup_line / nd
    } else {
      0.0
    },
    avg_unique_token_ratio: if n > 0 {
      sum_unique_tok / nd
    } else {
      0.0
    },
    link_density,
    encoding: "utf-8",
    warnings,
    examples,
  }
}

///|
fn quality_json(r : QualityReport) -> String {
  let langs = r.languages.map(p => q(p.0) + ":" + p.1.to_string()).join(",")
  let domains = r.domains
    .map(p => {
      "{\"domain\":" + q(p.0) + ",\"documents\":" + p.1.to_string() + "}"
    })
    .join(",")
  let labels = ["0.0-0.2", "0.2-0.4", "0.4-0.6", "0.6-0.8", "0.8-1.0"]
  let hist : Array[String] = []
  for i in 0..<5 {
    hist.push(
      "{\"bucket\":" +
      q(labels[i]) +
      ",\"count\":" +
      r.histogram[i].to_string() +
      "}",
    )
  }
  let warnings = r.warnings.map(q).join(",")
  let examples = r.examples
    .map(e => {
      "{\"url\":" +
      q(e.url) +
      ",\"title\":" +
      oq(e.title) +
      ",\"language\":" +
      q(e.language) +
      ",\"quality_score\":" +
      jd(e.quality_score) +
      ",\"char_count\":" +
      e.char_count.to_string() +
      "}"
    })
    .join(",")
  "{\"file\":" +
  q(r.file) +
  ",\"source\":{\"kind\":\"corpus\",\"path\":" +
  q(r.file) +
  "},\"documents\":" +
  r.documents.to_string() +
  ",\"total_chars\":" +
  r.total_chars.to_string() +
  ",\"total_words\":" +
  r.total_words.to_string() +
  ",\"avg_chars\":" +
  jd(r.avg_chars) +
  ",\"median_chars\":" +
  jd(r.median_chars) +
  ",\"min_chars\":" +
  r.min_chars.to_string() +
  ",\"max_chars\":" +
  r.max_chars.to_string() +
  ",\"avg_words\":" +
  jd(r.avg_words) +
  ",\"quality_score\":{\"mean\":" +
  jd(r.quality_mean) +
  ",\"p50\":" +
  jd(r.quality_p50) +
  ",\"p90\":" +
  jd(r.quality_p90) +
  "},\"languages\":{" +
  langs +
  "},\"domains\":[" +
  domains +
  "],\"quality_histogram\":[" +
  hist.join(",") +
  "],\"duplicates\":{\"exact_sha256\":" +
  r.duplicates_exact.to_string() +
  ",\"simhash_near\":" +
  r.duplicates_simhash.to_string() +
  ",\"minhash_near\":" +
  r.duplicates_minhash.to_string() +
  "},\"avg_alpha_ratio\":" +
  jd(r.avg_alpha_ratio) +
  ",\"avg_duplicate_line_ratio\":" +
  jd(r.avg_duplicate_line_ratio) +
  ",\"avg_unique_token_ratio\":" +
  jd(r.avg_unique_token_ratio) +
  ",\"link_density\":" +
  ojd(r.link_density) +
  ",\"encoding\":" +
  q(r.encoding) +
  ",\"extraction\":null,\"warnings\":[" +
  warnings +
  "],\"examples\":[" +
  examples +
  "],\"artifact\":null}"
}

///|
fn quality_text(r : QualityReport) -> String {
  let langs = r.languages.map(p => "\{p.0}=\{p.1}").join(", ")
  let domains = r.domains.map(p => "\{p.0}=\{p.1}").join(", ")
  "File: \{r.file}\nDocuments: \{r.documents}\nTotal chars: \{r.total_chars}\nTotal words: \{r.total_words}\nAvg chars: \{jd(r.avg_chars)}\nMedian chars: \{jd(r.median_chars)}\nQuality score: mean=\{jd(r.quality_mean)} p50=\{jd(r.quality_p50)} p90=\{jd(r.quality_p90)}\nLanguages: \{langs}\nDomains: \{domains}\nDuplicates: exact=\{r.duplicates_exact} simhash=\{r.duplicates_simhash} minhash=\{r.duplicates_minhash}"
}

///|
async fn cmd_quality(path : String, opts : Options) -> Int32 raise CliError {
  let (preview, max_docs) = quality_params_from_options(opts)
  let docs = load_corpus_docs(path) catch {
    Data(msg) => return report_data_error(opts.json, msg)
    e => raise e
  }
  if docs.length() > max_docs {
    return report_data_error(
      opts.json,
      "corpus has \{docs.length()} documents, exceeding --max-documents \{max_docs}",
    )
  }
  let report = analyze_quality_docs(docs, path, preview)
  let json = quality_json(report)
  match opts.output {
    Some(p) => write_file_bytes(p, @utf8.encode(json + "\n"))
    None => ()
  }
  if opts.json {
    println(json)
  } else {
    println(quality_text(report))
  }
  0
}
