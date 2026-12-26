#!/usr/bin/env python3
"""A stand-in for `codex app-server` (codex-cli 0.163.0 protocol subset) for mint's tests.

Speaks newline-delimited JSON-RPC without the "jsonrpc" field, and exits with status 2 when a
message carries one. Turn behaviour is driven by keywords in the prompt:

  NEED_APPROVAL  ask item/commandExecution/requestApproval and echo the decision
  TOOL           call the dynamic tool read_section and echo its answer
  FAIL           complete the turn with status "failed"
  AUTHFAIL       fail the turn with codexErrorInfo "unauthorized"
  HANG           never finish until turn/interrupt
  CRASH          exit mid-turn with an ANSI-coloured error on stderr
  COMMENTARY     send a commentary message before the final answer
  ECHO_PARAMS    the final answer is the JSON of the thread/start and turn/start params
  BADJSON        with an outputSchema, answer with prose
  FENCED         with an outputSchema, wrap the JSON in a ``` fence
  RETRYERR       send a retrying error notification, then answer normally

`fake/stats` answers how many turn/interrupt and thread/unsubscribe requests arrived.
FAKE_CODEX_LOGGED_OUT=1 makes account/read report no account.

With the first argument "peer" it is a plain JSON-RPC peer instead, for the transport tests:
echo, delayed, fail, notifyThenReply, burst, unicode, ask, die and sleep.
"""

import json
import os
import sys
import threading
import time

lock = threading.Lock()
out = sys.stdout.buffer


def encode(message):
    return json.dumps(message, separators=(",", ":"), ensure_ascii=False).encode("utf-8") + b"\n"


def write(data):
    with lock:
        out.write(data)
        out.flush()


def send(messages, split=False):
    data = b"".join(encode(m) for m in messages)
    if not split:
        write(data)
        return
    with lock:
        cut = max(1, len(data) // 3)
        out.write(data[:cut])
        out.flush()
        time.sleep(0.005)
        out.write(data[cut:])
        out.flush()


def exit_now(code):
    sys.stdout.flush()
    sys.stderr.flush()
    os._exit(code)


waiting = {}  # our server request id -> (event, slot)
next_server_id = [1000]


def server_request(method, params):
    with lock:
        request_id = next_server_id[0]
        next_server_id[0] += 1
    event = threading.Event()
    slot = {}
    waiting[request_id] = (event, slot)
    send([{"id": request_id, "method": method, "params": params}])
    event.wait()
    return slot.get("reply")


def answer_client(message):
    entry = waiting.pop(message.get("id"), None)
    if entry is not None:
        entry[1]["reply"] = message
        entry[0].set()


# ---------------------------------------------------------------------------- peer mode


def peer_request(request_id, method, params):
    if method == "echo":
        send([{"id": request_id, "result": {"params": params, "hasJsonrpc": False}}])
    elif method == "delayed":
        threading.Timer(params["ms"] / 1000.0, lambda: send([{"id": request_id, "result": params["value"]}])).start()
    elif method == "fail":
        send([{"id": request_id, "error": {"code": 42, "message": "nope", "data": {"why": "test"}}}])
    elif method == "notifyThenReply":
        send([{"method": "peer/event", "params": {"n": 1}}, {"id": request_id, "result": "ok"}])
    elif method == "burst":
        first = encode({"method": "peer/event", "params": {"n": 1}}) + encode({"method": "peer/event", "params": {"n": 2}})
        last = encode({"id": request_id, "result": "burst-done"})
        write(first + last[:5])
        time.sleep(0.02)
        write(last[5:])
    elif method == "unicode":
        # Split inside the two-byte "é" so a read ends mid-character.
        data = encode({"id": request_id, "result": "h\u00e9llo \u2713"})
        cut = data.index(b"\xc3") + 1
        write(data[:cut])
        time.sleep(0.02)
        write(data[cut:])
    elif method == "ask":
        def run():
            reply = server_request(params["method"], {"q": 1})
            reply.pop("jsonrpc", None)
            send([{"id": request_id, "result": reply}])
        threading.Thread(target=run, daemon=True).start()
    elif method == "die":
        sys.stderr.write("fatal: something broke\n")
        exit_now(7)
    elif method == "sleep":
        pass


def peer_line(message):
    if "method" not in message:
        answer_client(message)
    elif "id" not in message:
        send([{"method": "peer/gotNotification", "params": {"method": message["method"], "hasJsonrpc": "jsonrpc" in message}}])
    else:
        peer_request(message["id"], message["method"], message.get("params"))


# --------------------------------------------------------------------------- codex mode

threads = {}  # threadId -> thread/start params
turns = {}  # turnId -> interrupt function
stats = {"interrupts": 0, "unsubscribes": 0}
next_id = [1]


def new_id(prefix):
    with lock:
        value = next_id[0]
        next_id[0] += 1
    return f"{prefix}-{value}"


def turn_object(turn_id, status, error=None, items=None):
    return {"id": turn_id, "items": items or [], "status": status, "error": error}


def run_turn(thread_id, turn_id, params):
    prompt = "\n".join(i.get("text", "") for i in params["input"])
    done = threading.Event()

    def complete(status, error=None, items=None):
        if done.is_set():
            return
        done.set()
        turns.pop(turn_id, None)
        send([{"method": "turn/completed", "params": {"threadId": thread_id, "turn": turn_object(turn_id, status, error, items)}}])

    turns[turn_id] = lambda: complete("interrupted")
    send([{"method": "turn/started", "params": {"threadId": thread_id, "turn": turn_object(turn_id, "inProgress")}}])
    time.sleep(0.005)

    if "CRASH" in prompt:
        sys.stderr.write("\x1b[31mERROR\x1b[0m fake codex: simulated crash\n")
        time.sleep(0.01)
        exit_now(3)
    if "HANG" in prompt:
        return
    if "AUTHFAIL" in prompt:
        complete("failed", {"message": "unexpected status 401 Unauthorized", "codexErrorInfo": "unauthorized", "additionalDetails": None})
        return
    if "FAIL" in prompt:
        error = {"message": "model exploded", "codexErrorInfo": "other", "additionalDetails": None}
        send([{"method": "error", "params": {"error": error, "willRetry": False, "threadId": thread_id, "turnId": turn_id}}])
        complete("failed", error)
        return
    if "RETRYERR" in prompt:
        error = {"message": "stream disconnected", "codexErrorInfo": "other", "additionalDetails": None}
        send([{"method": "error", "params": {"error": error, "willRetry": True, "threadId": thread_id, "turnId": turn_id}}])

    suffix = ""
    if "NEED_APPROVAL" in prompt:
        reply = server_request("item/commandExecution/requestApproval", {"threadId": thread_id, "turnId": turn_id, "itemId": "cmd-1", "command": "rm -rf /tmp/whatever"})
        suffix = " decision=" + str((reply.get("result") or {}).get("decision", "error:%s" % (reply.get("error") or {}).get("code")))
    if "TOOL" in prompt:
        reply = server_request("item/tool/call", {"threadId": thread_id, "turnId": turn_id, "callId": "call-1", "namespace": None, "tool": "read_section", "arguments": {"section": "s1"}})
        result = reply.get("result") or {}
        texts = "".join(item.get("text", "") for item in result.get("contentItems", []))
        suffix = f" tool={texts} success={str(result.get('success')).lower()}"

    if "COMMENTARY" in prompt:
        item = {"type": "agentMessage", "id": f"{turn_id}-c", "text": "Thinking out loud.", "phase": "commentary"}
        send([
            {"method": "item/started", "params": {"item": dict(item, text=""), "threadId": thread_id, "turnId": turn_id}},
            {"method": "item/agentMessage/delta", "params": {"threadId": thread_id, "turnId": turn_id, "itemId": item["id"], "delta": item["text"]}},
            {"method": "item/completed", "params": {"item": item, "threadId": thread_id, "turnId": turn_id}},
        ])

    if "ECHO_PARAMS" in prompt:
        answer = json.dumps({"thread": threads.get(thread_id), "turn": params}, separators=(",", ":"))
    elif params.get("outputSchema") is not None:
        body = json.dumps({"answer": " ".join(prompt.split())}, separators=(",", ":"))
        if "BADJSON" in prompt:
            answer = "Sorry, here is prose."
        elif "FENCED" in prompt:
            answer = "```json\n" + body + "\n```"
        else:
            answer = body
    else:
        answer = f"Hello from fake codex: {prompt}{suffix}"

    item_id = f"{turn_id}-m"
    third = -(-len(answer) // 3)
    chunks = [c for c in (answer[:third], answer[third:2 * third], answer[2 * third:]) if c]
    send([{"method": "item/reasoning/textDelta", "params": {"threadId": thread_id, "turnId": turn_id, "itemId": "r1", "delta": "SECRET_REASONING"}}])
    item = {"type": "agentMessage", "id": item_id, "text": answer, "phase": "final_answer"}
    send([{"method": "item/started", "params": {"item": dict(item, text=""), "threadId": thread_id, "turnId": turn_id}}])
    for index, delta in enumerate(chunks):
        if done.is_set():
            return
        send([{"method": "item/agentMessage/delta", "params": {"threadId": thread_id, "turnId": turn_id, "itemId": item_id, "delta": delta}}], split=index == 0)
        time.sleep(0.01)
    if done.is_set():
        return
    send([{"method": "item/completed", "params": {"item": item, "threadId": thread_id, "turnId": turn_id}}])
    complete("completed", None, [item])


def codex_request(request_id, method, params):
    if method == "initialize":
        send([{"id": request_id, "result": {"userAgent": "fake-codex/0.163.0", "codexHome": "/tmp/fake"}}])
    elif method == "account/read":
        if os.environ.get("FAKE_CODEX_LOGGED_OUT") == "1":
            account = None
        else:
            account = {"type": "chatgpt", "email": "learner@example.com", "planType": "plus"}
        send([{"id": request_id, "result": {"account": account, "requiresOpenaiAuth": True}}])
    elif method == "model/list":
        if params.get("cursor") is None:
            data = [
                {"id": "m1", "model": "gpt-test", "displayName": "GPT Test", "description": "Fast", "hidden": False, "isDefault": True},
                {"id": "m2", "model": "gpt-hidden", "displayName": "Hidden", "description": "", "hidden": True, "isDefault": False},
            ]
            send([{"id": request_id, "result": {"data": data, "nextCursor": "page2"}}])
        else:
            data = [{"id": "m3", "model": "", "displayName": "", "description": "Second page", "hidden": False, "isDefault": False}]
            send([{"id": request_id, "result": {"data": data, "nextCursor": None}}])
    elif method == "thread/start":
        thread_id = new_id("thread")
        threads[thread_id] = params
        send([{"id": request_id, "result": {"thread": {"id": thread_id}, "model": params.get("model") or "fake-model"}}])
    elif method == "thread/unsubscribe":
        stats["unsubscribes"] += 1
        threads.pop(params["threadId"], None)
        send([{"id": request_id, "result": {"status": "unsubscribed"}}])
    elif method == "turn/start":
        if params["threadId"] not in threads:
            send([{"id": request_id, "error": {"code": -32600, "message": "thread not found"}}])
            return
        turn_id = new_id("turn")
        send([{"id": request_id, "result": {"turn": turn_object(turn_id, "inProgress")}}])
        threading.Thread(target=run_turn, args=(params["threadId"], turn_id, params), daemon=True).start()
    elif method == "turn/interrupt":
        stats["interrupts"] += 1
        send([{"id": request_id, "result": {}}])
        interrupt = turns.get(params["turnId"])
        if interrupt is not None:
            interrupt()
    elif method == "fake/stats":
        send([{"id": request_id, "result": dict(stats)}])
    else:
        send([{"id": request_id, "error": {"code": -32601, "message": f"unknown method {method}"}}])


def codex_line(message):
    if "method" in message and "id" in message:
        codex_request(message["id"], message["method"], message.get("params") or {})
    elif "method" not in message:
        answer_client(message)


def main():
    handle = peer_line if len(sys.argv) > 1 and sys.argv[1] == "peer" else codex_line
    for raw in sys.stdin.buffer:
        line = raw.strip()
        if not line:
            continue
        message = json.loads(line)
        if "jsonrpc" in message:
            sys.stderr.write("fake codex: unexpected jsonrpc field\n")
            exit_now(2)
        handle(message)
    exit_now(0)


main()
