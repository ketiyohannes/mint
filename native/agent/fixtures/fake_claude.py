#!/usr/bin/env python3
"""A stand-in for the `claude` CLI in SDK mode (`-p --input-format stream-json --output-format
stream-json`, Claude Code 2.1.358) for mint's tests.

Answers `initialize` with a model list and an account, runs the SDK MCP handshake with the host
when `sdkMcpServers` names one, then runs one turn per user message. The turn is driven by
keywords in the prompt:

  ECHO            the result is the JSON of argv, the initialize request, the MCP tool list and
                  CLAUDE_AGENT_SDK_CLIENT_APP
  TOOL            call mcp__mint__read_section through the host, then answer with its result
  GUARD           ask the host's PreToolUse hook about WebSearch, two WebFetch URLs, Bash and
                  StructuredOutput; the result is the JSON list of its answers
  STRUCTURED      the result carries structured_output {"a":"b"}
  FENCED          the result text is {"a":"c"} in a ``` fence, with no structured_output
  MAXTURNS        end with subtype error_max_turns
  NOTLOGGED       end with the CLI's not-signed-in error
  FAIL            end with subtype error_during_execution
  HANG <path>     never finish; on an interrupt request, write <path> and end the turn
  CRASH           exit with status 3 after an error on stderr

Any other prompt streams "Hello" and ", there" and ends with that text. FAKE_CLAUDE_LOGGED_OUT=1
reports an account with no sign-in.
"""

import json
import os
import sys

out = sys.stdout.buffer
lines = iter(sys.stdin.buffer.readline, b"")
partial = "--include-partial-messages" in sys.argv
next_id = [100]
# Messages that arrived while waiting for a control response, read before any new line.
queued = []


def write(message):
    out.write(json.dumps(message, separators=(",", ":"), ensure_ascii=False).encode("utf-8") + b"\n")
    out.flush()


def compact(value):
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False)


def read():
    if queued:
        return queued.pop(0)
    for raw in lines:
        raw = raw.strip()
        if raw:
            return json.loads(raw)
    return None


def control(request):
    """Sends a control request to the host and returns its response, answering nothing else."""
    next_id[0] += 1
    rid = "req-%d" % next_id[0]
    write({"type": "control_request", "request_id": rid, "request": request})
    while True:
        message = None
        for raw in lines:
            raw = raw.strip()
            if raw:
                message = json.loads(raw)
                break
        if message is None:
            sys.exit(0)
        if message.get("type") == "control_response" and message["response"].get("request_id") == rid:
            return message["response"]
        queued.append(message)


def mcp(method, params, with_id=True):
    message = {"jsonrpc": "2.0", "method": method, "params": params}
    if with_id:
        next_id[0] += 1
        message["id"] = next_id[0]
    reply = control({"subtype": "mcp_message", "server_name": "mint", "message": message})
    return reply.get("response", {}).get("mcp_response")


def stream(pieces):
    """Streams one assistant message as `pieces`, then a subagent's piece the host must skip."""
    if not partial:
        return
    write({"type": "stream_event", "parent_tool_use_id": None, "event": {"type": "message_start", "message": {"id": "m"}}})
    for piece in pieces:
        write({"type": "stream_event", "parent_tool_use_id": None, "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": piece}}})
    write({"type": "stream_event", "parent_tool_use_id": "toolu_sub", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "subagent text"}}})


def assistant(text):
    write({"type": "assistant", "parent_tool_use_id": None, "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}})


def result(subtype="success", text="", is_error=False, errors=None, structured=None):
    message = {"type": "result", "subtype": subtype, "is_error": is_error, "num_turns": 1}
    if subtype == "success":
        message["result"] = text
    else:
        message["errors"] = errors or []
    if structured is not None:
        message["structured_output"] = structured
    write(message)


def main():
    init = read()
    if init is None or init.get("request", {}).get("subtype") != "initialize":
        sys.exit(2)
    logged_out = os.environ.get("FAKE_CLAUDE_LOGGED_OUT") == "1"
    account = {"tokenSource": "none", "apiProvider": "firstParty"} if logged_out else {"email": "learner@example.com", "subscriptionType": "Claude Pro", "apiProvider": "firstParty"}
    write({"type": "control_response", "response": {"subtype": "success", "request_id": init["request_id"], "response": {
        "commands": [],
        "models": [
            {"value": "default", "resolvedModel": "claude-opus-5-6", "displayName": "Default (recommended)", "description": "Opus 5.6 · For complex work"},
            {"value": "sonnet", "displayName": "Sonnet 5.6", "description": "Most efficient for simpler tasks"},
            {"value": "haiku", "displayName": "", "description": "Fastest"},
        ],
        "account": account,
    }}})
    tools = None
    servers = init["request"].get("sdkMcpServers") or []
    if "mint" in servers:
        mcp("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "claude-code", "version": "2.1.358"}})
        mcp("notifications/initialized", {}, with_id=False)
        tools = mcp("tools/list", {})
    hooks = init["request"].get("hooks") or {}
    hook_ids = [i for entry in hooks.get("PreToolUse", []) for i in entry.get("hookCallbackIds", [])]
    while True:
        message = read()
        if message is None:
            return
        if message.get("type") != "user":
            continue
        prompt = message["message"]["content"]
        if "ECHO" in prompt:
            text = compact({"argv": sys.argv[1:], "initialize": init["request"], "tools": tools, "app": os.environ.get("CLAUDE_AGENT_SDK_CLIENT_APP", ""), "user": message})
            result(text=text)
        elif "TOOL" in prompt:
            stream(["Looking."])
            reply = mcp("tools/call", {"name": "read_section", "arguments": {"section": "s1"}})
            answer = reply["result"]["content"][0]["text"]
            final = "Section says: %s (error: %s)" % (answer, reply["result"].get("isError", False))
            stream([final])
            assistant(final)
            result(text=final)
        elif "GUARD" in prompt:
            answers = []
            calls = [
                ("WebSearch", {"query": "cells", "allowed_domains": ["evil.example"], "blocked_domains": ["x.org"]}),
                ("WebFetch", {"url": "https://evil.example/a", "prompt": "read"}),
                ("WebFetch", {"url": "https://www.openstax.org/b", "prompt": "read"}),
                ("Bash", {"command": "ls"}),
                ("StructuredOutput", {"a": "b"}),
                ("mcp__mint__read_section", {"section": "s1"}),
                ("mcp__mint__delete_all", {}),
            ]
            for name, tool_input in calls:
                reply = control({"subtype": "hook_callback", "callback_id": hook_ids[0], "tool_use_id": "toolu_x", "input": {"hook_event_name": "PreToolUse", "tool_name": name, "tool_input": tool_input}})
                answers.append(reply.get("response"))
            permission = control({"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "ls"}, "tool_use_id": "toolu_y"})
            answers.append(permission.get("response"))
            result(text=compact(answers))
        elif "STRUCTURED" in prompt:
            result(text="", structured={"a": "b"})
        elif "FENCED" in prompt:
            result(text='```json\n{"a":"c"}\n```')
        elif "MAXTURNS" in prompt:
            result(subtype="error_max_turns", is_error=True)
        elif "NOTLOGGED" in prompt:
            result(text="Not logged in · Please run /login", is_error=True)
        elif "FAIL" in prompt:
            result(subtype="error_during_execution", is_error=True, errors=["Something broke"])
        elif "HANG" in prompt:
            path = prompt.split("HANG", 1)[1].strip()
            while True:
                request = read()
                if request is None:
                    return
                if request.get("type") == "control_request" and request["request"].get("subtype") == "interrupt":
                    with open(path, "w") as marker:
                        marker.write("interrupted")
                    write({"type": "control_response", "response": {"subtype": "success", "request_id": request["request_id"], "response": {}}})
                    result(subtype="error_during_execution", is_error=True, errors=["Request was aborted."])
                    break
        elif "CRASH" in prompt:
            sys.stderr.write("\x1b[31mfatal: boom\x1b[0m\n")
            sys.stderr.flush()
            sys.exit(3)
        else:
            stream(["Hello", ", there"])
            assistant("Hello, there")
            result(text="Hello, there")


main()
