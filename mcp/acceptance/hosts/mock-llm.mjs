#!/usr/bin/env node
// Deterministic local LLM API stub used to drive MCP hosts headless without an external
// account or API key. It speaks the Anthropic Messages API, the OpenAI Responses API, and
// the OpenAI Chat Completions API, and scripts the Archive Audit workflow:
//   register_archive -> inspect_archive -> validate_archive (sample-timemachine.wacz)
//   register_archive -> inspect_archive -> validate_archive (sample-cli.warc)
// The host under test performs its own MCP client work (config loading, server spawn,
// initialize, tools/list, tools/call, result handling); only the model backend is stubbed.
import { createServer } from "node:http";
import { appendFileSync, writeFileSync } from "node:fs";

const args = process.argv.slice(2);
let port = 0;
let logFile = null;
let waczPath = null;
let warcPath = null;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--port") port = Number(args[++i]);
  else if (args[i] === "--log") logFile = args[++i];
  else if (args[i] === "--wacz") waczPath = args[++i];
  else if (args[i] === "--warc") warcPath = args[++i];
  else if (args[i] === "--help" || args[i] === "-h") {
    console.log("Usage: node mock-llm.mjs --port PORT --log FILE --wacz PATH --warc PATH");
    process.exit(0);
  } else {
    throw new Error(`unknown argument: ${args[i]}`);
  }
}
if (logFile) writeFileSync(logFile, "");

const FINAL_TEXT =
  "Archive Audit complete: registered, inspected, and strictly validated both sample-timemachine.wacz and sample-cli.warc via the moon-warc MCP server.";

let counter = 0;
const nextId = (prefix) => `${prefix}_${Date.now().toString(36)}${(counter += 1).toString(36)}`;

function log(entry) {
  if (!logFile) return;
  appendFileSync(logFile, `${JSON.stringify(entry)}\n`);
}

function findTool(tools, needle) {
  if (!Array.isArray(tools)) return null;
  for (const tool of tools) {
    if (tool?.type === "namespace" && Array.isArray(tool.tools)) {
      for (const nested of tool.tools) {
        const nestedName = nested?.name ?? nested?.function?.name ?? null;
        if (typeof nestedName === "string" && nestedName.includes(needle)) {
          return { name: nestedName, namespace: tool.name ?? null };
        }
      }
      continue;
    }
    const name = tool?.name ?? tool?.function?.name ?? null;
    if (typeof name === "string" && name.includes(needle)) return { name, namespace: null };
  }
  return null;
}

function toolNames(tools) {
  if (!Array.isArray(tools)) return [];
  const out = [];
  for (const tool of tools) {
    if (tool?.type === "namespace" && Array.isArray(tool.tools)) {
      for (const nested of tool.tools) {
        const name = nested?.name ?? nested?.function?.name ?? null;
        if (name) out.push(`${tool.name}.${name}`);
      }
    } else {
      const name = tool?.name ?? tool?.function?.name ?? null;
      if (name) out.push(name);
    }
  }
  return out;
}

function lastArchiveId(text) {
  if (typeof text !== "string") return null;
  const matches = text.match(/arc_[0-9A-Za-z]+/g);
  return matches ? matches[matches.length - 1] : null;
}

function extractText(value) {
  if (typeof value === "string") return value;
  if (Array.isArray(value)) {
    return value.map((part) => (typeof part === "string" ? part : part?.text ?? part?.content ?? "")).join("\n");
  }
  if (value && typeof value === "object") return JSON.stringify(value);
  return "";
}

function normalizeAnthropic(body) {
  const toolCalls = [];
  const toolResults = [];
  for (const msg of body.messages ?? []) {
    const blocks = Array.isArray(msg.content) ? msg.content : [{ type: "text", text: String(msg.content ?? "") }];
    for (const block of blocks) {
      if (!block || typeof block !== "object") continue;
      if (block.type === "tool_use") toolCalls.push({ name: block.name, input: block.input });
      if (block.type === "tool_result") toolResults.push(extractText(block.content));
    }
  }
  return { toolCalls, toolResults, tools: body.tools ?? [] };
}

function normalizeResponses(body) {
  const toolCalls = [];
  const toolResults = [];
  const input = Array.isArray(body.input) ? body.input : [];
  for (const item of input) {
    if (!item || typeof item !== "object") continue;
    if (item.type === "function_call") {
      let parsed = null;
      try {
        parsed = JSON.parse(item.arguments ?? "{}");
      } catch {
        parsed = item.arguments;
      }
      toolCalls.push({ name: item.name, ...(item.namespace ? { namespace: item.namespace } : {}), input: parsed });
    }
    if (item.type === "function_call_output") toolResults.push(extractText(item.output));
  }
  return { toolCalls, toolResults, tools: body.tools ?? [] };
}

function normalizeChat(body) {
  const toolCalls = [];
  const toolResults = [];
  for (const msg of body.messages ?? []) {
    if (msg.role === "assistant" && Array.isArray(msg.tool_calls)) {
      for (const call of msg.tool_calls) {
        let parsed = null;
        try {
          parsed = JSON.parse(call.function?.arguments ?? "{}");
        } catch {
          parsed = call.function?.arguments;
        }
        toolCalls.push({ name: call.function?.name, input: parsed });
      }
    }
    if (msg.role === "tool") toolResults.push(extractText(msg.content));
  }
  return { toolCalls, toolResults, tools: body.tools ?? [] };
}

function planStep(norm) {
  const step = norm.toolCalls.length;
  const archiveId = lastArchiveId(norm.toolResults[norm.toolResults.length - 1] ?? "");
  const register = findTool(norm.tools, "register_archive");
  const inspect = findTool(norm.tools, "inspect_archive");
  const validate = findTool(norm.tools, "validate_archive");
  if (step === 0 && register) {
    return { kind: "tool", ...register, input: { source: { kind: "path", path: waczPath } } };
  }
  if (step === 1 && inspect && archiveId) {
    return { kind: "tool", ...inspect, input: { archive_id: archiveId } };
  }
  if (step === 2 && validate && archiveId) {
    return { kind: "tool", ...validate, input: { archive_id: archiveId, mode: "strict" } };
  }
  if (step === 3 && register) {
    return { kind: "tool", ...register, input: { source: { kind: "path", path: warcPath } } };
  }
  if (step === 4 && inspect && archiveId) {
    return { kind: "tool", ...inspect, input: { archive_id: archiveId } };
  }
  if (step === 5 && validate && archiveId) {
    return { kind: "tool", ...validate, input: { archive_id: archiveId, mode: "strict" } };
  }
  const submit = findTool(norm.tools, "submit_and_exit");
  if (submit) {
    return { kind: "tool", ...submit, input: { summary: FINAL_TEXT, verified: true } };
  }
  return { kind: "text", text: FINAL_TEXT };
}

function sse(res, event, data) {
  res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}"));
      } catch (err) {
        reject(err);
      }
    });
    req.on("error", reject);
  });
}

function logRequest(api, norm, step) {
  log({
    api,
    step: norm.toolCalls.length,
    toolCalls: norm.toolCalls,
    toolResults: norm.toolResults,
    tools: toolNames(norm.tools),
    plan: step,
  });
}

function handleAnthropic(body, res) {
  const norm = normalizeAnthropic(body);
  const step = planStep(norm);
  const model = body.model ?? "stub-model";
  const id = nextId("msg");
  logRequest("anthropic", norm, step);
  if (body.stream === true) {
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
    sse(res, "message_start", {
      type: "message_start",
      message: {
        id,
        type: "message",
        role: "assistant",
        model,
        content: [],
        stop_reason: null,
        stop_sequence: null,
        usage: { input_tokens: 100, output_tokens: 1 },
      },
    });
    if (step.kind === "tool") {
      sse(res, "content_block_start", {
        type: "content_block_start",
        index: 0,
        content_block: { type: "tool_use", id: nextId("toolu"), name: step.name, input: {} },
      });
      sse(res, "content_block_delta", {
        type: "content_block_delta",
        index: 0,
        delta: { type: "input_json_delta", partial_json: JSON.stringify(step.input) },
      });
      sse(res, "content_block_stop", { type: "content_block_stop", index: 0 });
      sse(res, "message_delta", {
        type: "message_delta",
        delta: { stop_reason: "tool_use", stop_sequence: null },
        usage: { output_tokens: 30 },
      });
    } else {
      sse(res, "content_block_start", { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } });
      sse(res, "content_block_delta", { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: step.text } });
      sse(res, "content_block_stop", { type: "content_block_stop", index: 0 });
      sse(res, "message_delta", {
        type: "message_delta",
        delta: { stop_reason: "end_turn", stop_sequence: null },
        usage: { output_tokens: 30 },
      });
    }
    sse(res, "message_stop", { type: "message_stop" });
    res.end();
    return;
  }
  const content =
    step.kind === "tool"
      ? [{ type: "tool_use", id: nextId("toolu"), name: step.name, input: step.input }]
      : [{ type: "text", text: step.text }];
  res.writeHead(200, { "content-type": "application/json" });
  res.end(
    JSON.stringify({
      id,
      type: "message",
      role: "assistant",
      model,
      content,
      stop_reason: step.kind === "tool" ? "tool_use" : "end_turn",
      stop_sequence: null,
      usage: { input_tokens: 100, output_tokens: 30 },
    }),
  );
}

function responsesUsage() {
  return {
    input_tokens: 100,
    input_tokens_details: { cached_tokens: 0 },
    output_tokens: 30,
    output_tokens_details: { reasoning_tokens: 0 },
    total_tokens: 130,
  };
}

function handleResponses(body, res) {
  const norm = normalizeResponses(body);
  const step = planStep(norm);
  const model = body.model ?? "stub-model";
  const respId = nextId("resp");
  logRequest("responses", norm, step);
  const baseResponse = {
    id: respId,
    object: "response",
    created_at: Math.floor(Date.now() / 1000),
    status: "in_progress",
    model,
    output: [],
    parallel_tool_calls: true,
    tool_choice: "auto",
    tools: [],
  };
  if (step.kind === "tool") {
    const callId = nextId("call");
    const itemId = nextId("fc");
    const argsJson = JSON.stringify(step.input);
    const item = {
      id: itemId,
      type: "function_call",
      status: "completed",
      arguments: argsJson,
      call_id: callId,
      name: step.name,
      ...(step.namespace ? { namespace: step.namespace } : {}),
    };
    if (body.stream === true) {
      res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
      sse(res, "response.created", { type: "response.created", response: baseResponse });
      sse(res, "response.output_item.added", {
        type: "response.output_item.added",
        output_index: 0,
        item: { ...item, status: "in_progress", arguments: "" },
      });
      sse(res, "response.function_call_arguments.delta", {
        type: "response.function_call_arguments.delta",
        item_id: itemId,
        output_index: 0,
        delta: argsJson,
      });
      sse(res, "response.function_call_arguments.done", {
        type: "response.function_call_arguments.done",
        item_id: itemId,
        output_index: 0,
        arguments: argsJson,
      });
      sse(res, "response.output_item.done", { type: "response.output_item.done", output_index: 0, item });
      sse(res, "response.completed", {
        type: "response.completed",
        response: { ...baseResponse, status: "completed", output: [item], usage: responsesUsage() },
      });
      res.end();
      return;
    }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ ...baseResponse, status: "completed", output: [item], usage: responsesUsage() }));
    return;
  }
  const itemId = nextId("msg");
  const item = {
    id: itemId,
    type: "message",
    status: "completed",
    role: "assistant",
    content: [{ type: "output_text", text: step.text, annotations: [] }],
  };
  if (body.stream === true) {
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
    sse(res, "response.created", { type: "response.created", response: baseResponse });
    sse(res, "response.output_item.added", {
      type: "response.output_item.added",
      output_index: 0,
      item: { id: itemId, type: "message", status: "in_progress", role: "assistant", content: [] },
    });
    sse(res, "response.output_text.delta", {
      type: "response.output_text.delta",
      item_id: itemId,
      output_index: 0,
      content_index: 0,
      delta: step.text,
    });
    sse(res, "response.output_text.done", {
      type: "response.output_text.done",
      item_id: itemId,
      output_index: 0,
      content_index: 0,
      text: step.text,
    });
    sse(res, "response.output_item.done", { type: "response.output_item.done", output_index: 0, item });
    sse(res, "response.completed", {
      type: "response.completed",
      response: { ...baseResponse, status: "completed", output: [item], usage: responsesUsage() },
    });
    res.end();
    return;
  }
  res.writeHead(200, { "content-type": "application/json" });
  res.end(JSON.stringify({ ...baseResponse, status: "completed", output: [item], usage: responsesUsage() }));
}

function handleChat(body, res) {
  const norm = normalizeChat(body);
  const step = planStep(norm);
  const model = body.model ?? "stub-model";
  const id = nextId("chatcmpl");
  const created = Math.floor(Date.now() / 1000);
  logRequest("chat", norm, step);
  if (step.kind === "tool") {
    const callId = nextId("call");
    const argsJson = JSON.stringify(step.input);
    if (body.stream === true) {
      res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
      res.write(
        `data: ${JSON.stringify({
          id,
          object: "chat.completion.chunk",
          created,
          model,
          choices: [
            {
              index: 0,
              delta: {
                role: "assistant",
                content: null,
                tool_calls: [{ index: 0, id: callId, type: "function", function: { name: step.name, arguments: "" } }],
              },
              finish_reason: null,
            },
          ],
        })}\n\n`,
      );
      res.write(
        `data: ${JSON.stringify({
          id,
          object: "chat.completion.chunk",
          created,
          model,
          choices: [{ index: 0, delta: { tool_calls: [{ index: 0, function: { arguments: argsJson } }] }, finish_reason: null }],
        })}\n\n`,
      );
      res.write(
        `data: ${JSON.stringify({
          id,
          object: "chat.completion.chunk",
          created,
          model,
          choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }],
          usage: { prompt_tokens: 100, completion_tokens: 30, total_tokens: 130 },
        })}\n\n`,
      );
      res.write("data: [DONE]\n\n");
      res.end();
      return;
    }
    res.writeHead(200, { "content-type": "application/json" });
    res.end(
      JSON.stringify({
        id,
        object: "chat.completion",
        created,
        model,
        choices: [
          {
            index: 0,
            message: {
              role: "assistant",
              content: null,
              tool_calls: [{ id: callId, type: "function", function: { name: step.name, arguments: argsJson } }],
            },
            finish_reason: "tool_calls",
          },
        ],
        usage: { prompt_tokens: 100, completion_tokens: 30, total_tokens: 130 },
      }),
    );
    return;
  }
  if (body.stream === true) {
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache", connection: "keep-alive" });
    res.write(
      `data: ${JSON.stringify({
        id,
        object: "chat.completion.chunk",
        created,
        model,
        choices: [{ index: 0, delta: { role: "assistant", content: step.text }, finish_reason: null }],
      })}\n\n`,
    );
    res.write(
      `data: ${JSON.stringify({
        id,
        object: "chat.completion.chunk",
        created,
        model,
        choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
        usage: { prompt_tokens: 100, completion_tokens: 30, total_tokens: 130 },
      })}\n\n`,
    );
    res.write("data: [DONE]\n\n");
    res.end();
    return;
  }
  res.writeHead(200, { "content-type": "application/json" });
  res.end(
    JSON.stringify({
      id,
      object: "chat.completion",
      created,
      model,
      choices: [{ index: 0, message: { role: "assistant", content: step.text }, finish_reason: "stop" }],
      usage: { prompt_tokens: 100, completion_tokens: 30, total_tokens: 130 },
    }),
  );
}

const server = createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", "http://127.0.0.1");
  if (req.method === "GET" && url.pathname === "/v1/models") {
    res.writeHead(200, { "content-type": "application/json" });
    res.end(JSON.stringify({ object: "list", data: [{ id: "stub-model", object: "model", owned_by: "local" }] }));
    return;
  }
  if (req.method !== "POST") {
    res.writeHead(404, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: { message: "not found" } }));
    return;
  }
  let body;
  try {
    body = await readBody(req);
  } catch (err) {
    res.writeHead(400, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: { message: `bad json: ${err}` } }));
    return;
  }
  try {
    if (url.pathname === "/v1/messages") {
      handleAnthropic(body, res);
    } else if (url.pathname === "/v1/messages/count_tokens") {
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ input_tokens: 100 }));
    } else if (url.pathname === "/v1/responses" || url.pathname === "/responses") {
      handleResponses(body, res);
    } else if (url.pathname === "/v1/chat/completions" || url.pathname === "/chat/completions") {
      handleChat(body, res);
    } else {
      log({ api: "unknown", path: url.pathname });
      res.writeHead(404, { "content-type": "application/json" });
      res.end(JSON.stringify({ error: { message: `unknown path ${url.pathname}` } }));
    }
  } catch (err) {
    log({ api: "error", path: url.pathname, error: String(err?.stack ?? err) });
    res.writeHead(500, { "content-type": "application/json" });
    res.end(JSON.stringify({ error: { message: String(err) } }));
  }
});

server.listen(port, "127.0.0.1", () => {
  process.stdout.write(`LISTENING ${server.address().port}\n`);
});
