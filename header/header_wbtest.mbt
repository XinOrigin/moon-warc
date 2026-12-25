///|
test "eq_ci folds ASCII letters only and rejects identical non-ASCII" {
  assert_true(eq_ci("Ab-Z9", "aB-z9"))
  assert_true(eq_ci("", ""))
  assert_false(eq_ci("ab", "abc"))
  assert_false(eq_ci("A[", "a{"))
  assert_false(eq_ci("é", "é"))
  assert_false(eq_ci("É", "é"))
  assert_false(eq_ci("a名", "A名"))
  assert_false(eq_ci("K", "k"))
  assert_false(eq_ci("k", "K"))
}
