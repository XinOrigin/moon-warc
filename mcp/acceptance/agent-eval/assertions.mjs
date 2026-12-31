import { isDeepStrictEqual } from "node:util";

function isObj(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

export function getPath(obj, pathValue) {
  if (!pathValue) return obj;
  const parts = String(pathValue).replace(/\[(\d+)\]/g, ".$1").split(".").filter(Boolean);
  let current = obj;
  for (const part of parts) {
    if (current === null || current === undefined) return undefined;
    current = current[part];
  }
  return current;
}

export function sizeOf(value) {
  if (value === null || value === undefined) return undefined;
  if (typeof value === "string" || Array.isArray(value)) return value.length;
  if (isObj(value)) return Object.keys(value).length;
  return undefined;
}

export function resolveValue(value, steps) {
  if (typeof value === "string" && value.startsWith("$")) {
    const match = /^\$([A-Za-z0-9_]+)\.(.+)$/.exec(value);
    if (match) {
      const base = steps?.[match[1]];
      if (!base) throw new Error(`unknown step ref ${value}`);
      return getPath(base, match[2]);
    }
  }
  return value;
}

export function evalWhere(item, where, steps) {
  const actual = getPath(item, where.path);
  const expected = resolveValue(where.value, steps);
  return applyOp(where.op, actual, expected, where, steps);
}

export function applyOp(op, actual, expected, assertion = {}, steps = {}) {
  switch (op) {
    case "eq":
      return isDeepStrictEqual(actual, expected);
    case "ne":
      return !isDeepStrictEqual(actual, expected);
    case "gt":
      return typeof actual === "number" && typeof expected === "number" && actual > expected;
    case "gte":
      return typeof actual === "number" && typeof expected === "number" && actual >= expected;
    case "sum_gte": {
      if (!isObj(actual) || !Array.isArray(assertion.keys)) return false;
      const values = assertion.keys.map((key) => actual[key]);
      return values.every((value) => typeof value === "number") && values.reduce((sum, value) => sum + value, 0) >= expected;
    }
    case "lt":
      return typeof actual === "number" && typeof expected === "number" && actual < expected;
    case "lte":
      return typeof actual === "number" && typeof expected === "number" && actual <= expected;
    case "exists":
      return actual !== undefined && actual !== null;
    case "not_exists":
      return actual === undefined || actual === null;
    case "contains":
      if (typeof actual === "string") return actual.includes(String(expected));
      if (Array.isArray(actual)) return actual.some((item) => isDeepStrictEqual(item, expected));
      return false;
    case "not_contains":
      if (typeof actual === "string") return !actual.includes(String(expected));
      if (Array.isArray(actual)) return !actual.some((item) => isDeepStrictEqual(item, expected));
      return true;
    case "matches":
      return typeof actual === "string" && new RegExp(String(expected)).test(actual);
    case "in":
      return Array.isArray(expected) && expected.some((item) => isDeepStrictEqual(actual, item));
    case "length_eq":
      return sizeOf(actual) === expected;
    case "length_gte":
      return typeof sizeOf(actual) === "number" && sizeOf(actual) >= expected;
    case "length_lte":
      return typeof sizeOf(actual) === "number" && sizeOf(actual) <= expected;
    case "type":
      if (expected === "array") return Array.isArray(actual);
      if (expected === "null") return actual === null;
      if (expected === "integer") return Number.isInteger(actual);
      return typeof actual === expected;
    case "has_code":
      return (
        Array.isArray(actual) &&
        actual.some(
          (item) =>
            isObj(item) &&
            item.code === expected &&
            (assertion.severity === undefined || item.severity === assertion.severity),
        )
      );
    case "not_has_code":
      return (
        Array.isArray(actual) &&
        !actual.some(
          (item) =>
            isObj(item) &&
            item.code === expected &&
            (assertion.severity === undefined || item.severity === assertion.severity),
        )
      );
    case "every":
      return Array.isArray(actual) && actual.length > 0 && actual.every((item) => evalWhere(item, assertion.where, steps));
    case "some":
      return Array.isArray(actual) && actual.some((item) => evalWhere(item, assertion.where, steps));
    default:
      throw new Error(`unknown assertion op: ${op}`);
  }
}

export function evaluateAssertion(assertion, steps = {}) {
  const base = assertion.step ? steps?.[assertion.step] : { steps };
  if (!base) {
    return {
      step: assertion.step ?? null,
      path: assertion.path,
      op: assertion.op,
      expected: assertion.value,
      value: assertion.value,
      actual: null,
      ok: false,
      pass: false,
      error: `unknown step ${assertion.step}`,
    };
  }
  const actual = getPath(base, assertion.path);
  let expected;
  let ok = false;
  let error;
  try {
    expected = resolveValue(assertion.value, steps);
    ok = applyOp(assertion.op, actual, expected, assertion, steps);
  } catch (err) {
    error = err.message;
  }
  return {
    step: assertion.step ?? null,
    path: assertion.path,
    op: assertion.op,
    expected: assertion.value,
    value: assertion.value,
    actual,
    ok,
    pass: ok,
    ...(error ? { error } : {}),
  };
}

export function evaluateAssertions(assertions, steps = {}) {
  return (assertions ?? []).map((assertion) => evaluateAssertion(assertion, steps));
}

function normalizeAnswerText(answer, ignoreCase) {
  const text = String(answer ?? "");
  return ignoreCase ? text.toLowerCase() : text;
}

function answerValues(check) {
  if (Array.isArray(check.values)) return check.values;
  if (check.value !== undefined) return [check.value];
  if (check.expected !== undefined) return [check.expected];
  return [];
}

export function evaluateAnswerCheck(check, answer) {
  const op = check.op ?? (Array.isArray(check.values) ? "contains_all" : check.pattern || check.regex ? "matches" : "contains");
  const ignoreCase = check.ignore_case === true || check.case_insensitive === true || check.case_sensitive === false;
  const text = normalizeAnswerText(answer, ignoreCase);
  const name = check.name ?? op;
  const expected = check.values ?? check.pattern ?? check.regex ?? check.value ?? check.expected ?? null;
  let pass = false;
  let error;
  try {
    switch (op) {
      case "contains_all": {
        const values = answerValues(check);
        pass = values.length > 0 && values.every((value) => text.includes(normalizeAnswerText(value, ignoreCase)));
        break;
      }
      case "contains_any": {
        const values = answerValues(check);
        pass = values.some((value) => text.includes(normalizeAnswerText(value, ignoreCase)));
        break;
      }
      case "contains": {
        const values = answerValues(check);
        pass = values.length > 0 && values.every((value) => text.includes(normalizeAnswerText(value, ignoreCase)));
        break;
      }
      case "not_contains":
      case "contains_none": {
        const values = answerValues(check);
        pass = values.every((value) => !text.includes(normalizeAnswerText(value, ignoreCase)));
        break;
      }
      case "matches":
      case "regex":
      case "matches_all":
      case "regex_all": {
        const patterns = Array.isArray(check.values) ? check.values : [check.pattern ?? check.regex ?? check.value ?? check.expected];
        const flags = ignoreCase ? "i" : "";
        pass = patterns.length > 0 && patterns.every((pattern) => new RegExp(String(pattern), flags).test(String(answer ?? "")));
        break;
      }
      case "matches_any":
      case "regex_any": {
        const patterns = Array.isArray(check.values) ? check.values : [check.pattern ?? check.regex ?? check.value ?? check.expected];
        const flags = ignoreCase ? "i" : "";
        pass = patterns.some((pattern) => new RegExp(String(pattern), flags).test(String(answer ?? "")));
        break;
      }
      case "not_matches": {
        const patterns = Array.isArray(check.values) ? check.values : [check.pattern ?? check.regex ?? check.value ?? check.expected];
        const flags = ignoreCase ? "i" : "";
        pass = patterns.every((pattern) => !new RegExp(String(pattern), flags).test(String(answer ?? "")));
        break;
      }
      case "eq":
      case "equals": {
        const expectedText = normalizeAnswerText(check.value ?? check.expected ?? "", ignoreCase).trim();
        pass = normalizeAnswerText(answer, ignoreCase).trim() === expectedText;
        break;
      }
      case "ne":
      case "not_equals": {
        const expectedText = normalizeAnswerText(check.value ?? check.expected ?? "", ignoreCase).trim();
        pass = normalizeAnswerText(answer, ignoreCase).trim() !== expectedText;
        break;
      }
      case "length_eq":
        pass = String(answer ?? "").length === Number(check.value ?? check.expected);
        break;
      case "length_gte":
        pass = String(answer ?? "").length >= Number(check.value ?? check.expected);
        break;
      case "length_lte":
        pass = String(answer ?? "").length <= Number(check.value ?? check.expected);
        break;
      case "exists":
      case "not_empty":
        pass = String(answer ?? "").trim().length > 0;
        break;
      case "number_eq":
      case "numeric_eq":
      case "number":
      case "numeric": {
        const numbers = String(answer ?? "").match(/-?\d+(?:\.\d+)?/g) ?? [];
        const target = Number(check.value ?? check.expected);
        const tolerance = Number(check.tolerance ?? 0);
        pass = numbers.some((raw) => Math.abs(Number(raw) - target) <= tolerance);
        break;
      }
      case "numeric_range": {
        const numbers = String(answer ?? "").match(/-?\d+(?:\.\d+)?/g) ?? [];
        const min = check.min !== undefined ? Number(check.min) : -Infinity;
        const max = check.max !== undefined ? Number(check.max) : Infinity;
        pass = numbers.some((raw) => Number(raw) >= min && Number(raw) <= max);
        break;
      }
      case "all": {
        const checks = Array.isArray(check.checks) ? check.checks : [];
        pass = checks.length > 0 && checks.every((item) => evaluateAnswerCheck(item, answer).pass);
        break;
      }
      case "any": {
        const checks = Array.isArray(check.checks) ? check.checks : [];
        pass = checks.some((item) => evaluateAnswerCheck(item, answer).pass);
        break;
      }
      default:
        throw new Error(`unknown answer check op: ${op}`);
    }
  } catch (err) {
    error = err.message;
    pass = false;
  }
  return {
    name,
    op,
    pass,
    expected,
    ...(error ? { error } : {}),
  };
}

export function evaluateAnswerChecks(checks, answer) {
  return (checks ?? []).map((check) => evaluateAnswerCheck(check, answer));
}
