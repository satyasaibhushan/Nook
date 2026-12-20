#!/usr/bin/env python3
"""Exercise a throwaway Nook build over MCP against synthetic local pages."""
import argparse
import json
import re
import socket
import tempfile
import threading
import time
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import bench
import experiment

PAGE = b"""<!doctype html><title>Open roles</title>
<article id="a"><h2>Engineer</h2><button>Apply</button></article>
<article id="b"><h2>Researcher</h2><span>Remote</span><button>Apply</button></article>
<form onsubmit="return false">
<label>Name<input required id="name"></label>
<label>City<select id="city" onchange="this.selectedIndex=0">
<option>Choose</option><option value="il">Springfield</option><option value="mo">Springfield</option></select></label>
<label>Password<input type=password value="fixture-password"></label>
<button type=button id="step">Next</button>
<button type=button id="save" onclick="window.saveForm()">Save</button>
</form>
<div id="choices" role="listbox"><div role="option" onclick="this.setAttribute('aria-selected','true')">Remote only</div></div>
<button id="target" onmousemove="if (event.isTrusted) this.dataset.moved='yes'"
        ondblclick="if (event.isTrusted) this.dataset.twice='yes'">Target</button>
<button id="destination" style="margin-left:150px" onmouseup="if(event.isTrusted) this.dataset.drop='yes'">Destination</button>
<div id="result" role="status">Pending</div><script>
let count = 0;
function saveForm() {
  count++;
  fetch('/save', {method:'POST'}).then(() => setTimeout(() => {
    document.querySelector('#result').textContent = 'Saved ' + count;
  }, 500));
}
</script>"""


class Site(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(PAGE)

    def do_POST(self):
        self.send_response(201)
        self.end_headers()


class Client:
    def __init__(self, token):
        self.token = token
        self.session = str(uuid.uuid4())
        self.calls = 0

    def call(self, tool, *, fails=False, **args):
        self.calls += 1
        body = json.dumps({"jsonrpc": "2.0", "id": self.calls, "method": "tools/call",
                           "params": {"name": tool, "arguments": args}}).encode()
        request = urllib.request.Request(f"http://127.0.0.1:{bench.MCP_PORT}/mcp", data=body, headers={
            "Authorization": "Bearer " + self.token, "Content-Type": "application/json",
            "Mcp-Session-Id": self.session})
        with urllib.request.urlopen(request, timeout=40) as response:
            reply = json.load(response)
        result = reply["result"]
        content = "\n".join(item.get("text", "") for item in result["content"])
        assert "fixture-password" not in json.dumps(result), tool
        assert result.get("isError", False) == fails, (tool, content[:400])
        return content, result


def exercise(client, url):
    def call(name, **args):
        return client.call(name, tab="jobs", **args)

    call("navigateToURL", url=url, logins="none")
    outline, _ = call("snapshot")
    ref = re.search(r'button "Next".*?\[ref=([^\]]+)\]', outline).group(1)
    call("evaluate", code="document.querySelector('#step').innerText='Submit'")
    call("clickElement", ref=ref, fails=True)
    _, blocked = call("clickElement", text="Apply", fails=True)
    assert blocked["structuredContent"]["recovery"]["reason"] == "ambiguous"
    call("clickElement", text="Apply", within="#b")
    _, rows = call("query_rows", rowSelector="article", fields=[
        {"name": "title", "selector": "h2"}, {"name": "location", "selector": "span"}])
    assert rows["structuredContent"]["rows"] == [
        {"title": "Engineer", "location": None}, {"title": "Researcher", "location": "Remote"}]
    _, form = call("inspect_form")
    assert form["structuredContent"]["forms"][0]["fields"][0]["missing"]
    frames, _ = call("inspect_frames")
    assert '"frames"' in frames
    client.call("navigateToURL", tab="other", url=url)
    pages, _ = client.call("read_pages", tabs=["jobs", "other"], selector="h2")
    assert pages.count("Engineer") == 2
    call("fillField", label="Name", text="Sample", within="form")
    call("expect", selector="#name", value="Sample", exact=True)
    call("chooseOption", selector="#choices", option="Remote only")
    call("expect", selector="#choices [aria-selected=true]", state="visible")
    target = re.search(r'button "Target".*?\[ref=([^\]]+)\]', outline).group(1)
    call("hover", ref=target)
    call("expect", selector="#target[data-moved=yes]", state="visible")
    call("doubleClick", ref=target)
    call("expect", selector="#target[data-twice=yes]", state="visible")
    dest = re.search(r'button "Destination".*?\[ref=([^\]]+)\]', outline).group(1)
    call("drag", ref=target, destinationRef=dest)
    call("expect", selector="#destination[data-drop=yes]", state="visible")
    call("screenshot", labels=True, fails=True)
    call("evaluate", code="document.querySelector('input[type=password]').remove()")
    _, crop = call("screenshot", cropRef=target)
    assert crop["content"][0]["type"] == "image"
    _, image = call("screenshot", labels=True)
    assert any(part["type"] == "image" for part in image["content"])
    assert any(part["type"] == "text" and "ref" in part["text"] for part in image["content"])
    call("fill", selector="#city", value="Springfield", fails=True)
    call("fill", selector="#city", value="il", fails=True)
    call("fill", selector="#name", value="Test")
    _, filled = call("inspect_form")
    assert not filled["structuredContent"]["forms"][0]["fields"][0]["missing"]
    key = str(uuid.uuid4())
    action = dict(selector="#save", actionId=key, verify={"selector": "#result", "text": "Saved 1"})
    content, result = call("clickElement", **action)
    assert result["structuredContent"]["receipt"]["outcome"] == "verified", content
    assert "POST 201" in content, content
    _, duplicate = call("clickElement", **action)
    assert duplicate["structuredContent"]["receipt"] == result["structuredContent"]["receipt"]
    call("clickElement", selector="#save", verify=action["verify"], fails=True)
    call("expect", selector="#result", text="Saved 1", exact=True)
    _, pending = call("clickElement", selector="#b button", verify={"selector": "#result", "text": "Never visible"})
    assert pending["structuredContent"]["receipt"]["outcome"] == "pending"
    assert pending["structuredContent"]["recovery"]["nextTool"] == "expect"
    client.call("closeTabs", all=True)


def main(path):
    app = bench.App(path)
    assert app.bundle == "com.gstudios.nook.perf"
    with experiment.exclusive(), tempfile.TemporaryDirectory() as state, ThreadingHTTPServer(("127.0.0.1", 0), Site) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}/"
        with urllib.request.urlopen(url, timeout=2) as response:
            assert response.read() == PAGE
        with socket.socket() as check:
            check.bind(("127.0.0.1", 0))
            bench.MCP_PORT = check.getsockname()[1]
        try:
            app.defaults()
            _, ready = app.launch(state)
            assert ready and app.token and app.proc.poll() is None
            client = Client(app.token)
            start = time.monotonic()
            exercise(client, url)
            print(f"Passed {client.calls} calls in {time.monotonic()-start:.2f}s")
        finally:
            app.quit(graceful=False)
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    main(parser.parse_args().app)
