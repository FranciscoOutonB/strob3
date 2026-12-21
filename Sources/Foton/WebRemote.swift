import Foundation
import FotonCore
import Network

/// A small HTTP server with a phone-friendly control page. Actions use the same addresses as OSC (/foton/go…).
@MainActor
final class WebRemote {
    weak var controller: ShowController?
    private(set) var error: String?
    private var listener: NWListener?
    private var port = 0
    private var key = ""
    /// Wrong keys in a row; past a few, every request waits, so a key can't be guessed by brute force.
    private var failures = 0

    func setEnabled(_ on: Bool, port: Int, key: String) {
        self.key = key
        failures = 0
        listener?.cancel()
        listener = nil
        error = nil
        guard on else { return }
        self.port = port
        do {
            let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 8080)
            l.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.serve(connection) }
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed(let e) = state {
                    Task { @MainActor in self?.error = "No se pudo abrir el puerto \(port): \(e.localizedDescription)" }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            self.error = "No se pudo abrir el puerto \(port): \(error.localizedDescription)"
        }
    }

    /// Addresses to open from a phone on the same network, key included.
    static func urls(port: Int, key: String) -> [String] {
        NetworkInterface.list().map { "http://\($0.address):\(port)/?k=\(key)" }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                    let response = self.respond(to: head)
                    // After repeated wrong keys, answer slowly: guessing 50 bits stays out of reach.
                    let send = { connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() }) }
                    if self.failures > 5 { DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: send) } else { send() }
                } else if done || error != nil || buffer.count > 65_536 {
                    connection.cancel()
                } else {
                    self.receive(connection, buffer: buffer)
                }
            }
        }
    }

    private func respond(to head: String) -> Data {
        let requestLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, let url = URLComponents(string: String(parts[1])) else {
            return Self.http(400, "text/plain", Data("Bad request".utf8))
        }
        let query = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        // Everything under /api needs the key; the page itself carries no data.
        if url.path.hasPrefix("/api/") {
            guard !key.isEmpty, DesignToken.matches(query["k"], key) else {
                failures += 1
                return Self.http(401, "text/plain", Data("Falta la clave: abre el enlace que muestra STROB3".utf8))
            }
            failures = 0
        }
        let method = parts[0].uppercased()
        switch url.path {
        case "/", "/index.html":
            return Self.http(200, "text/html; charset=utf-8", Data(Self.page.utf8))
        case "/api/state":
            return Self.http(200, "application/json", stateJSON())
        case "/api/show":
            // The whole show file, for Foton on the iPad ("Recibir de la Mac").
            guard let controller, let data = try? ShowFile.encode(controller.document) else {
                return Self.http(404, "text/plain", Data("Sin show".utf8))
            }
            return Self.http(200, "application/json", data, filename: controller.showName)
        case "/api/osc":
            // POST /api/osc?k=…&a=/foton/go&v=1  ·  string argument: &s=…  (GET changes nothing: links and
            // images on other pages can't trigger actions)
            guard method == "POST" else { return Self.http(405, "text/plain", Data("Usa POST".utf8)) }
            guard let address = query["a"], address.hasPrefix("/foton/") else {
                return Self.http(400, "text/plain", Data("Falta a=/foton/…".utf8))
            }
            var args: [OSCArgument] = []
            if let v = query["v"], let n = Float(v) { args.append(.float(n)) }
            if let s = query["s"] { args.append(.string(s)) }
            if let action = OSC.action(for: OSCMessage(address, args)) { controller?.perform(action) }
            return Self.http(200, "application/json", stateJSON())
        default:
            return Self.http(404, "text/plain", Data("No encontrado".utf8))
        }
    }

    private func stateJSON() -> Data {
        guard let controller else { return Data("{}".utf8) }
        let s = controller.remoteStatus()
        let json: [String: Any] = [
            "show": s.show, "timecode": s.timecode, "bpm": s.bpm, "master": s.master,
            "blackout": s.blackout, "highlight": s.highlight, "programmer": s.programmer,
            "strobe": s.strobe, "chase": s.chase, "blinder": s.blinder, "list": s.selectedList,
            "beat": controller.beatPhase,
            "executors": s.executors.map { ["name": $0.name, "cue": $0.cueNumber, "cueName": $0.cueName,
                                            "level": $0.level, "active": $0.active] },
        ]
        return (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
    }

    private static func http(_ status: Int, _ type: String, _ body: Data, filename: String? = nil) -> Data {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        // The show's name (percent-encoded) so the iPad can title what it received.
        let name = filename.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }
            .map { "X-Foton-Show: \($0)\r\n" } ?? ""
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\(name)Cache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        return out
    }

    static let page = #"""
<!doctype html>
<html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>STROB3</title>
<style>
:root{--bg:#111;--card:#1d1d1f;--fg:#f2f2f2;--dim:#8a8a8e;--go:#2fa84f;--acc:#FFB000;--brand:#FFB000;--warn:#e5484d;--yel:#f5c518}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;user-select:none;-webkit-user-select:none}
body{margin:0;background:var(--bg);color:var(--fg);font:15px -apple-system,system-ui,sans-serif;padding:12px 16px 40px}
header{display:flex;justify-content:space-between;align-items:baseline;margin-bottom:10px}
h1{font-size:17px;margin:0}.brand{color:var(--brand);letter-spacing:.06em;font-weight:800}.tc{font-family:ui-monospace,monospace;color:var(--dim)}
.row{display:flex;gap:8px;margin:8px 0;flex-wrap:wrap}
button{flex:1;min-width:64px;border:0;border-radius:10px;padding:16px 8px;font-size:16px;font-weight:600;background:var(--card);color:var(--fg)}
button:active,button.on{filter:brightness(1.6)}
.go{background:var(--go)}.warn.on{background:var(--warn)}.yel.on{background:var(--yel);color:#111}.acc.on{background:var(--acc);color:#0E0B07}
.card{background:var(--card);border-radius:12px;padding:10px;margin:10px 0}
.ex{display:flex;align-items:center;gap:8px;margin:6px 0}.ex .n{flex:1;min-width:0}
.ex .n b{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.ex .n span{color:var(--dim);font-size:13px}
.card button:not(.go){background:#2c2c2e}.ex button{flex:0 0 auto;padding:12px 14px}.ex.active .n b{color:#4ade80}
input[type=range]{width:100%}label{color:var(--dim);font-size:13px}
.bpm{display:flex;align-items:center;gap:8px}.dot{width:12px;height:12px;border-radius:6px;background:#333}
form{display:flex;gap:8px}input[type=text]{flex:1;min-width:0;border-radius:10px;border:0;padding:12px;background:var(--card);color:var(--fg);font:15px ui-monospace,monospace}
</style></head><body>
<header><h1><span class="brand">STROB3</span> <span id="show"></span></h1><span class="tc" id="tc"></span></header>
<div class="row"><button class="go" onclick="act('/foton/go',1)">GO</button><button onclick="act('/foton/back',1)">Atrás</button><button onclick="act('/foton/off',1)">Off</button></div>
<div class="card"><div class="bpm"><div class="dot" id="dot"></div><b id="bpm">—</b> BPM<div style="flex:1"></div>
<button style="flex:0 0 90px" onclick="act('/foton/tap',1)">Tap</button></div></div>
<div class="row">
<button class="acc" id="strobe" data-hold="/foton/strobe" data-v="16">Strobe</button>
<button class="yel" id="blinder" data-hold="/foton/blinder" data-v="1">Blinder</button>
<button class="acc" id="chase" data-hold="/foton/chase" data-v="8">Chase</button></div>
<div class="row"><button class="warn" id="blackout" onclick="act('/foton/blackout',state.blackout?0:1)">Blackout</button>
<button class="acc" id="highlight" onclick="act('/foton/highlight',state.highlight?0:1)">Highlight</button>
<button onclick="act('/foton/fxoff',1)">FX off</button></div>
<div class="card"><label>Master <span id="mv"></span></label><input type="range" id="master" min="0" max="100" oninput="act('/foton/master',this.value/100)"></div>
<div class="card" id="execs"></div>
<form onsubmit="cmd(event)"><input type="text" id="cmd" placeholder="Comando: 1 thru 4 at 50" autocapitalize="off" autocorrect="off"><button style="flex:0 0 70px">↵</button></form>
<script>
let state={};let dragging=false;
const K=encodeURIComponent(new URLSearchParams(location.search).get('k')||'');
function ok(r){if(r.status==401){document.getElementById('show').textContent='· abre el enlace con clave que muestra STROB3';throw 0}return r.json()}
function q(a,v,s){let u='/api/osc?k='+K+'&a='+encodeURIComponent(a);if(v!==undefined)u+='&v='+v;if(s!==undefined)u+='&s='+encodeURIComponent(s);return fetch(u,{method:'POST'}).then(ok).then(render).catch(()=>{})}
function act(a,v){return q(a,v)}
function cmd(e){e.preventDefault();const i=document.getElementById('cmd');if(i.value)q('/foton/cmd',undefined,i.value);i.value=''}
document.querySelectorAll('[data-hold]').forEach(b=>{
 const on=e=>{e.preventDefault();act(b.dataset.hold,b.dataset.v)};const off=e=>{e.preventDefault();act(b.dataset.hold,0)};
 b.addEventListener('touchstart',on,{passive:false});b.addEventListener('touchend',off);b.addEventListener('touchcancel',off);
 b.addEventListener('mousedown',on);b.addEventListener('mouseup',off);b.addEventListener('mouseleave',e=>{if(e.buttons)off(e)})});
document.getElementById('master').addEventListener('pointerdown',()=>dragging=true);
document.addEventListener('pointerup',()=>dragging=false);
function render(s){if(!s||!s.executors)return;state=s;
 document.getElementById('show').textContent=s.show?'· '+s.show:'';document.getElementById('tc').textContent=s.timecode;
 document.getElementById('bpm').textContent=s.bpm.toFixed(1);
 document.getElementById('dot').style.background=s.beat<0.2?'#4ade80':'#333';
 for(const k of ['blackout','highlight','blinder'])document.getElementById(k).classList.toggle('on',!!s[k]);
 document.getElementById('strobe').classList.toggle('on',s.strobe>0);document.getElementById('chase').classList.toggle('on',s.chase>0);
 if(!dragging)document.getElementById('master').value=Math.round(s.master*100);document.getElementById('mv').textContent=Math.round(s.master*100)+'%';
 const ex=document.getElementById('execs');
 ex.innerHTML=s.executors.map((e,i)=>`<div class="ex ${e.active?'active':''}"><div class="n"><b>${i+1} ${esc(e.name)}</b><span>${e.cue?esc(e.cue+' '+e.cueName):'—'} · ${Math.round(e.level*100)}%</span></div>
 <button class="go" onclick="act('/foton/exec/${i+1}/go',1)">GO</button><button onclick="act('/foton/exec/${i+1}/off',1)">Off</button>
 <button ontouchstart="event.preventDefault();act('/foton/exec/${i+1}/flash',1)" ontouchend="act('/foton/exec/${i+1}/flash',0)" onmousedown="act('/foton/exec/${i+1}/flash',1)" onmouseup="act('/foton/exec/${i+1}/flash',0)">Flash</button></div>`).join('')}
function esc(t){return String(t).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
const st=()=>fetch('/api/state?k='+K).then(ok).then(render).catch(()=>{});setInterval(st,400);st();
</script></body></html>
"""#
}
