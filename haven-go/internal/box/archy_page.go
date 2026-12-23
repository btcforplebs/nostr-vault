package box

import "html/template"

// archyNodeHelp says where Archy shows the npub its FIPS node answers to.
const archyNodeHelp = `It's in your node's dashboard, under Network, on the "F*ck IPs Mesh" card. The "Node npub" in Settings is a different key and won't work.`

// archyCodeHelp says where the owner finds the setup code. Archy shows it only
// for apps in its signed catalog, so an install by hand needs the command.
const archyCodeHelp = `It's on this app's page on your node. If you installed the app by hand, it isn't there. Run this on your node instead: <code>sudo cat /var/lib/archipelago/secrets/nostr-vault-setup-code</code>`

// archyTmpl is the setup page. No script: the page's CSP allows none.
var archyTmpl = template.Must(template.New("archy").Parse(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Nostr Vault</title>
<style>
body{font:16px/1.45 system-ui,sans-serif;background:#111;color:#eee;margin:0;display:flex;justify-content:center}
main{width:100%;max-width:30rem;padding:2rem 1.25rem;box-sizing:border-box}
h1{font-size:1.4rem;margin:0 0 .75rem}h2{font-size:1.1rem;margin:2rem 0 .5rem}
label{display:block;margin:1rem 0 .25rem;font-weight:600}
input{width:100%;box-sizing:border-box;padding:.6rem;border-radius:.5rem;border:1px solid #555;background:#1c1c1c;color:#eee;font:inherit}
button{margin-top:1rem;padding:.6rem 1.2rem;border:0;border-radius:.5rem;background:#7c3aed;color:#fff;font:inherit;font-weight:600}
button.quiet{background:#333;margin-top:0}button.bad{background:#b91c1c}
ul{list-style:none;padding:0}li{display:flex;gap:1rem;align-items:center;justify-content:space-between;padding:.75rem 0;border-top:1px solid #333}
.err{color:#ff8a8a}.ok{color:#8ce99a}.muted{color:#aaa;font-size:.9rem}
code{word-break:break-all;font-size:.8rem}a{color:#c4b5fd}
.qr{background:#fff;border-radius:.75rem;padding:.5rem;max-width:22rem}.qr svg{display:block;width:100%}
</style></head><body><main>
{{define "s"}}<input type="hidden" name="s" value="{{.}}">{{end}}
{{define "say"}}{{if .Error}}<p class="err" role="alert">{{.Error}}</p>{{end}}{{if .Note}}<p class="ok" role="status">{{.Note}}</p>{{end}}{{end}}
{{if eq .View "claim"}}
<h1>Set up Nostr Vault</h1>
<p>Claim this vault with your Nostr account. This happens once, and the owner can't be changed later.</p>
<p class="muted">Your browser may warn about this page's certificate. Your node made it itself, so the warning is expected on your home network.</p>
{{template "say" .}}
<form method="post" action="/setup">
<input type="hidden" name="do" value="claim">
<label for="npub">Your npub</label>
<input id="npub" name="npub" value="{{.Npub}}" placeholder="npub1…" autocomplete="off" autocapitalize="off" spellcheck="false" required>
<label for="node">Your node's npub</label>
<input id="node" name="node" value="{{.Node}}" placeholder="npub1…" autocomplete="off" autocapitalize="off" spellcheck="false" required>
<p class="muted">` + archyNodeHelp + `</p>
<label for="code">Setup code</label>
<input id="code" name="code" type="password" autocomplete="off" required>
<p class="muted">` + archyCodeHelp + `</p>
<p class="muted">Never paste your nsec here.</p>
<button type="submit">Claim this vault</button>
</form>
{{else if eq .View "https"}}
<h1>Open this page over HTTPS</h1>
<p>The setup code is only accepted over HTTPS, so nobody on your network can read it. Nothing was changed.</p>
<p>Open this app from your node again, with <code>https://</code> at the start of the address. Your browser may warn about the certificate. Your node made it itself, so the warning is expected on your home network.</p>
{{else if eq .View "code"}}
<h1>Nostr Vault</h1>
<p>Enter the setup code to add or remove devices.</p>
{{template "say" .}}
<form method="post" action="/setup">
<input type="hidden" name="do" value="open">
<label for="code">Setup code</label>
<input id="code" name="code" type="password" autocomplete="off" required>
<p class="muted">` + archyCodeHelp + `</p>
<button type="submit">Continue</button>
</form>
{{else if eq .View "devices"}}
<h1>Your devices</h1>
{{template "say" .}}
<p class="muted">Vault owner: <code>{{.Npub}}</code></p>
{{if .Devices}}<ul>{{$s := .Session}}{{range .Devices}}<li><span>{{if .Name}}{{.Name}}{{else}}Unnamed device{{end}}<br><code class="muted">{{.Npub}}</code></span>
<form method="post" action="/setup"><input type="hidden" name="do" value="remove">{{template "s" $s}}<input type="hidden" name="npub" value="{{.Npub}}"><button class="quiet" type="submit">Remove</button></form></li>{{end}}</ul>
{{else}}<p>No devices yet.</p>{{end}}
<form method="post" action="/setup"><input type="hidden" name="do" value="add">{{template "s" .Session}}<button type="submit">Add a device</button></form>
<h2>Your node's npub</h2>
<form method="post" action="/setup"><input type="hidden" name="do" value="node">{{template "s" .Session}}
<input name="node" aria-label="Your node's npub" value="{{.Node}}" autocomplete="off" autocapitalize="off" spellcheck="false" required>
<p class="muted">Change this only if your node got a new one. ` + archyNodeHelp + `</p>
<button class="quiet" type="submit">Save</button></form>
<h2>Tor</h2>
<p class="muted">Your node gives every app a Tor address. This vault doesn't need one: your devices reach it over the mesh. To turn it off, open Network in your node's dashboard, find Tor Services and switch off nostr-vault.</p>
{{else if eq .View "add"}}
<h1>Add a device</h1>
<p>Scan this in Nostr Vault on your phone or Mac. It works for one device, until {{.Until}} UTC.</p>
{{if .QR}}<div class="qr">{{.QR}}</div>{{end}}
<p>On this device already? <a href="{{.Link}}">Open Nostr Vault</a></p>
<p class="muted">Or copy this link into the app. Don't share it: it lets a device in.</p>
<p><code>{{.Link}}</code></p>
<form method="post" action="/setup">{{template "s" .Session}}<button type="submit">Done</button></form>
{{else if eq .View "remove"}}
<h1>Remove {{if .Device.Name}}{{.Device.Name}}{{else}}this device{{end}}?</h1>
<p>It can't reach this vault any more. Nothing in the vault is deleted.</p>
<form method="post" action="/setup"><input type="hidden" name="do" value="remove"><input type="hidden" name="sure" value="yes">{{template "s" .Session}}<input type="hidden" name="npub" value="{{.Device.Npub}}"><button class="bad" type="submit">Remove</button></form>
<form method="post" action="/setup">{{template "s" .Session}}<button type="submit">Keep it</button></form>
{{end}}
</main></body></html>
`))
