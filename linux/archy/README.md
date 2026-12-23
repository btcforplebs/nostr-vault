# Nostr Vault on Archy

Your own private Nostr relay and media vault, running as an app on your Archy (Archipelago OS) node.

> **Not ready for everyday use yet.**
> - The app image isn't published, so the install steps below can't be finished today.
> - No released Nostr Vault app can connect to a vault on Archy yet.
> - A normal Archy keeps the vault's port closed (see [step 3](#3-open-port-18185)).
>
> We have run the vault only on test copies of Archy 2.1.33, with no internet and with a test program instead of a
> real phone or Mac. We followed this guide on one of them. Steps marked **Not tested** haven't been tried on any node.

## What it is and what you need

The vault keeps a copy of your notes and media at home. Your phone and Mac reach it through
[FIPS Node](https://nostrvault.app/docs/mesh/fips-node/), the app that puts a device on the FIPS mesh, an encrypted
network between devices. Archy has a FIPS node of its own, so nothing extra runs on the box. Only devices you add can
use the vault, and it never asks for your secret key (nsec).

You need:

- An Archy node, and its dashboard password.
- A way to type commands on the node, with an account that can use `sudo`: SSH, or a keyboard and screen on the node.
  Some versions of Archy have **SSH login** in the dashboard's Settings; ours didn't show it.
- At least 10 GB of free space, plus room for your media.
- Your Nostr public key (`npub1…`).
- An iPhone, iPad or Mac with Nostr Vault and FIPS Node. Android can't use a vault on Archy yet.

In the commands and addresses below, replace `your-node.local` with your node's own name or home network address.

## Install it by hand

Nostr Vault isn't in Archy's app store yet. Run these commands on the node.

Before you paste a block of commands, run `sudo -v` by itself and enter your password. Otherwise the password question
can swallow the lines that follow it. Do it again if you have been away for a few minutes.

### 1. Download the app image

**Not tested, and not possible yet: the image isn't published.** `<IMAGE_ADDRESS>` stands for its address, which will
go here once it is.

```sh
cd / && sudo -u archipelago XDG_RUNTIME_DIR=/run/user/$(id -u archipelago) podman pull <IMAGE_ADDRESS>
```

Do this first. Archy won't download an app that isn't in its signed app list, but it will use one that is already on
the node.

### 2. Give Archy the app's description

```sh
curl -fLo /tmp/nostr-vault.yml https://raw.githubusercontent.com/btcforplebs/nostr-vault/master/linux/archy/manifest.yml
grep '^ *image:' /tmp/nostr-vault.yml
```

The second command must show the same address you used in step 1. If it doesn't, stop: the install won't work.

```sh
sudo install -D -m 644 /tmp/nostr-vault.yml /opt/archipelago/apps/nostr-vault/manifest.yml
sudo systemctl restart archipelago
```

The dashboard is away for a moment while Archy restarts. This also restarts Archy's mesh, so wait a couple of minutes
before you try to reach the node from a device.

Some nodes rebuild that folder every time Archy starts, which removes the file. If step 4 says the app is unknown, put
a second copy where Archy's developer guide says to, then restart again (**Not tested**):

```sh
sudo install -D -m 644 /tmp/nostr-vault.yml /opt/archipelago/web-ui/archipelago-runtime/apps/nostr-vault/manifest.yml
sudo systemctl restart archipelago
```

### 3. Open port 18185

The vault answers on port 18185. **A normal Archy keeps that port closed, on the mesh and on your home network, until
an Archy release allows it.** Until then you can open it yourself:

```sh
echo 'tcp dport 18185 accept' | sudo tee /etc/fips/fips.d/86-nostr-vault.nft
sudo chmod 644 /etc/fips/fips.d/86-nostr-vault.nft
sudo grep -q 18185 /etc/archipelago/host-firewall.nft || sudo sed -i 's/, 18181,/, 18181, 18185,/' /etc/archipelago/host-firewall.nft
sudo systemctl reload archipelago-host-firewall
```

Check it. Both commands must print a line with `18185`:

```sh
sudo nft list table inet fips | grep 18185
sudo nft list table inet archipelago_host | grep 18185
```

- The first change lets devices on the mesh reach the vault. The second lets your home network open the setup page.
- Anyone who can reach your node on the mesh can then knock on this port. The vault refuses everything that isn't
  signed by a device you added.
- This changes Archy's own firewall files. It survives a restart, but an Archy update may undo it, so run the two
  checks again after an update.
- Don't forward this port on your router. The vault doesn't need it.

### 4. Install the app

Paste this whole block. It asks for your dashboard password and tells Archy to install the vault. Replace
`<IMAGE_ADDRESS>` first.

```sh
cat > /tmp/install-nostr-vault.py <<'END'
import getpass, json, urllib.request
IMAGE = "<IMAGE_ADDRESS>"
URL = "http://127.0.0.1"
cookies = {}

def call(method, params):
    headers = {"Content-Type": "application/json", "Origin": URL}
    if cookies:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
        headers["X-CSRF-Token"] = cookies.get("csrf_token", "")
    body = json.dumps({"method": method, "params": params}).encode()
    reply = urllib.request.urlopen(urllib.request.Request(URL + "/rpc/v1", body, headers), timeout=300)
    for line in reply.headers.get_all("Set-Cookie") or []:
        name, _, value = line.split(";")[0].partition("=")
        cookies[name] = value
    answer = json.load(reply)
    if answer.get("error"):
        raise SystemExit(f"Archy said no: {answer['error']}")
    return answer.get("result")

call("auth.login", {"password": getpass.getpass("Dashboard password: ")})
print(call("package.install", {"id": "nostr-vault", "dockerImage": IMAGE}))
END
python3 /tmp/install-nostr-vault.py
```

This line at the end means it worked:

```
{'package_id': 'nostr-vault', 'status': 'installing'}
```

The password goes only to your own node. A dashboard with two-factor login is **Not tested**.

In the dashboard, open **Apps**, then the **Web** tab. The app takes a moment to show as running. Click its name to open
its page; later steps use the buttons there.

- The page shows `http://localhost:18185/setup` as an address. That won't work from another computer. Use the one under
  [Open the setup page](#open-the-setup-page) instead.
- If the page has a **Require dashboard login** switch, leave it off: your phone can't sign in to the dashboard, so it
  would probably be locked out (**Not tested**).

## Get the setup code

On the node:

```sh
sudo cat /var/lib/archipelago/secrets/nostr-vault-setup-code
```

It prints 64 letters and numbers. Your command prompt may follow straight after them; it isn't part of the code.

**Keep this code private. It never expires**, and it is all anyone who can open the setup page needs to add their own
device to your vault. You need it again whenever you add or remove a device, so a password manager is a good place for
it. If someone else sees it, [change it](#if-your-setup-code-leaks).

The setup page also says the code is on the app's page in the dashboard. That is only for later, once Nostr Vault is in
Archy's signed app list. After an install by hand it isn't there, so use the command above.

Once Nostr Vault is in that list, type `https://` yourself when you open the dashboard to show the code. The dashboard
also opens over plain `http://` and doesn't switch over, and then others on your network could read the code. Expect the
same certificate warning as for the setup page, explained below.

## Only install Archy apps you trust

Some Archy apps are allowed to use the node's own network directly. Such an app can reach the vault without going
through Archy's front door, and can pretend its connection is HTTPS. In our test the vault still refused it: a wrong
setup code didn't work, and neither did asking for a file without a device's signature. Even so, install only apps you
trust on the node that holds your vault, and never give another app your setup code.

## Copy your node's npub

The setup page also asks for your node's npub, the address your devices dial.

1. In the dashboard, open **Network**.
2. Find the card called **F\*ck IPs Mesh**.
3. Next to **FIPS npub**, choose **Copy**.

**Don't use the "Node npub" in Settings.** It is a different key, and your devices can't reach the vault with it.

## Open the setup page

**Expect a warning first.** Your browser will say the connection isn't private or the certificate isn't trusted. Your
node made its own certificate, and browsers only trust ones from companies they know. The connection is still
encrypted. Continue only if you are on your home network and the address is your own node's; the button is often under
**Advanced** or **Show Details**. If you see this warning on any other site, don't continue.

1. On your home network, open `https://your-node.local:18185/setup`. The `https://` matters: the vault won't take the
   setup code without it.
2. Enter your own npub, your node's npub and the setup code. Never enter your nsec.
3. Choose **Claim this vault**.

**Check your npub before you claim.** The vault then belongs to that account, and the owner can't be changed.

We tested this in Chrome on a computer, where you choose **Advanced**, then **Proceed**. Safari, Firefox and phone
browsers are **Not tested**.

## Add a device

**Not tested with a real phone or Mac.** The Nostr Vault app that can do this isn't released yet, so its wording may
change.

1. Open FIPS Node on the device. Add your node as a peer: paste the npub from the **F\*ck IPs Mesh** card, and your
   node's home network address followed by `:2121`. Keep FIPS Node running.
2. Open the setup page, enter the setup code and choose **Add a device**. A QR code appears. It works for one device,
   for 10 minutes.
3. In Nostr Vault on the device, choose **Add a vault on Archy** and scan the QR code, or paste the link shown under
   it. The app must be signed in to the account that owns the vault.

Don't share the QR code or the link: either one lets a device in. Don't scan Archy's own pairing QR code instead,
because that one signs in to your whole dashboard.

Using the vault away from home, over mobile data for example, is **Not tested**.

If your node ever gets a new npub, open the setup page, save the new one under **Your node's npub**, then add your
devices again.

## Remove a device

1. Open the setup page and enter the setup code.
2. Choose **Remove** next to the device, then **Remove** again.

The vault refuses the device from then on, stops its uploads and downloads, and throws away an unfinished upload.
Nothing already in the vault is deleted.

**A removed device can still finish a file that was nearly done.** In our tests, 30 to 42 MB that was already on its
way still arrived. Files the device saved earlier stay on it too.

## If your setup code leaks

Change the code first, then check your devices, so nobody can add
one again behind you. Your notes, media, owner and devices stay.

1. On the node, delete the old code. This removes only the code, not your vault:

   ```sh
   sudo rm /var/lib/archipelago/secrets/nostr-vault-setup-code
   ```

2. In the dashboard, open Nostr Vault and choose **Restart**. Archy makes a new code and starts the vault with it.
3. [Get the new code](#get-the-setup-code) and save it. It must be different from the old one.
4. Open the setup page and enter the **old** code. The page must refuse it. If it still works, choose **Stop** in the
   dashboard so nobody can use the vault, and ask for help.
5. Enter the new code and look through **Your devices**. Remove every device you don't know. A name can be made up, so
   if you aren't sure about one, remove it and add your own device again.
6. Check that **Your node's npub** still matches the one on the **F\*ck IPs Mesh** card. If it doesn't, save the right
   one before you add a device.

The restart also cancels any QR code or link for adding a device that hasn't been used yet, and signs out any setup
page that is still open. Make a new QR code if you need one.

A device someone else added could read your vault, and add or delete files, until you removed it. You can't take back
what it copied.

Archy's own backups include the setup code. Restoring one from before the change can bring the old code back, so do
these steps again if you restore one.

## Turn off the app's Tor address

Archy gives every app a Tor address. The vault doesn't need one, because your devices use the mesh.

1. In the dashboard, open **Network** and find **Tor Services**.
2. Switch off **nostr-vault**.

It stays off after restarts. We tested the setting itself, not the switch on the page. The address exists from the
moment you install until you turn it off, so do this soon after installing.

## Back up

**Archy's own backup doesn't include your vault**, even though the app's page may list "Automatic backups". Make your
own copy:

1. In the dashboard, open Nostr Vault and choose **Stop**.
2. On the node, copy the vault's folder to another disk. Replace `/path/to/your/disk` first:

   ```sh
   sudo tar --numeric-owner -C /var/lib/archipelago -czf /path/to/your/disk/nostr-vault-backup.tar.gz nostr-vault
   sudo chmod 600 /path/to/your/disk/nostr-vault-backup.tar.gz
   ```

   The second line stops other accounts on the node from reading it.

3. Choose **Start** in the dashboard.

The copy isn't encrypted and holds everything in your vault, so keep it somewhere safe.

### Restore a backup

**This deletes the vault that is on the node now** and puts the backup in its place. Anything added since the backup is
lost.

1. In the dashboard, open Nostr Vault and choose **Stop**.
2. Check that the backup can be read. Go on only if this prints `Backup is readable`:

   ```sh
   sudo tar -tzf /path/to/your/disk/nostr-vault-backup.tar.gz > /dev/null && echo "Backup is readable"
   ```

3. Replace the vault. The first line is the one that deletes:

   ```sh
   sudo rm -rf /var/lib/archipelago/nostr-vault
   sudo tar --numeric-owner -C /var/lib/archipelago -xzpf /path/to/your/disk/nostr-vault-backup.tar.gz
   ```

4. Choose **Start** in the dashboard.

In our test this brought back the owner, the device, the note and the files on the same node. Moving a vault to another
node this way is **Not tested**. A backup also brings back the device list from that day, so check it for devices you
have removed since.

## Update

Until Nostr Vault is in Archy's app store, an update means installing the new version over your old
data:

1. Make a backup, as above.
2. Uninstall the app and **keep its data**: leave **Delete app data and reset it** off.
3. Repeat install steps 1, 2 and 4 with the new version's image address.

Your owner, devices and setup code should still be there. We tested this by installing the same version again; going to
a newer version is **Not tested**, because there isn't one yet. The setup code file stays on the node, so don't delete it.

After an update to Archy itself, check that port 18185 is still open ([step 3](#3-open-port-18185)).

## Uninstall

1. In the dashboard, open Nostr Vault and choose **Uninstall**.
2. Choose what happens to your vault:
   - Leave **Delete app data and reset it** off to keep your notes and media on the node for later.
   - Turn it on to delete them for good. Make a backup first if you might want them.
3. **Don't skip this step: port 18185 stays open until you do it.** Close the port and remove the app's description:

   ```sh
   sudo rm -f /etc/fips/fips.d/86-nostr-vault.nft
   sudo sed -i 's/, 18181, 18185,/, 18181,/' /etc/archipelago/host-firewall.nft
   sudo systemctl reload archipelago-host-firewall
   sudo rm -rf /opt/archipelago/apps/nostr-vault /opt/archipelago/web-ui/archipelago-runtime/apps/nostr-vault
   sudo systemctl restart archipelago
   ```

   Skip the `sed` line if your Archy release opens port 18185 itself. The last line restarts Archy and its mesh, so your
   node may be out of reach for a couple of minutes.

The app image also stays on the node. To free that space (**Not tested**):

```sh
cd / && sudo -u archipelago XDG_RUNTIME_DIR=/run/user/$(id -u archipelago) podman rmi <IMAGE_ADDRESS>
```

The setup code stays on the node after an uninstall. If you deleted the vault's data and won't install it again, you
can remove the code too: `sudo rm /var/lib/archipelago/secrets/nostr-vault-setup-code`

Remove the vault in Nostr Vault on each device, and your node in FIPS Node if you added it only for this.
