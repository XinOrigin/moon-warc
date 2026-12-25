///|
test "corpus_eval accepts every documented profile" {
  assert_eq(@corpus_eval.profile_cleaning("basic"), Some(@corpus.Off))
  assert_eq(@corpus_eval.profile_cleaning("off"), Some(@corpus.Off))
  assert_eq(
    @corpus_eval.profile_cleaning("structural"),
    Some(@corpus.Structural),
  )
  assert_eq(
    @corpus_eval.profile_cleaning("link_density"),
    Some(@corpus.StructuralLinkDensity),
  )
}

///|
test "corpus_eval rejects unknown profiles instead of falling back" {
  assert_eq(@corpus_eval.profile_cleaning("link_densitty"), None)
  assert_eq(@corpus_eval.profile_cleaning(""), None)
}
