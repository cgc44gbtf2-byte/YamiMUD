# Installing on a fresh server

From an empty Ubuntu 24.04 or Debian 12 to a game that starts by itself and updates without disconnecting anyone. The engine needs Ruby 3.1 or later and nothing else.

## Install

```sh
sudo apt update && sudo apt install -y ruby git curl unzip
sudo useradd --system --home-dir /opt/yamimud --shell /usr/sbin/nologin yamimud
sudo install -d -o yamimud -g yamimud /opt/yamimud
```

Then put the engine into `/opt/yamimud`, in one of two ways:

- from your repository: `sudo -u yamimud git clone https://github.com/OWNER/REPOSITORY /opt/yamimud` (a private one asks for a GitHub login);
- from the release's ZIP: `unzip YamiMUD-1.1.7-ready.zip && sudo cp -a YamiMUD/. /opt/yamimud/ && sudo chown -R yamimud: /opt/yamimud`

The settings are in `/opt/yamimud/config/yamimud.yml` ([configuration](OPERATIONS.md#configuration)).

## Start

Save this as `/etc/systemd/system/yamimud.service`:

```ini
[Unit]
Description=YamiMUD
After=network-online.target
Wants=network-online.target

[Service]
User=yamimud
WorkingDirectory=/opt/yamimud
Environment=LANG=C.UTF-8
ExecStart=/usr/bin/ruby /opt/yamimud/bin/yamimud-supervisor
KillMode=mixed
TimeoutStopSec=90
Restart=on-failure
RestartSec=5
RestartPreventExitStatus=3
UMask=0077

[Install]
WantedBy=multi-user.target
```

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now yamimud      # starts now, and after every boot
sudo journalctl -u yamimud -f            # the log
sudo systemctl stop yamimud              # saves, makes a backup, stops
```

Exit status 3 means that the supervisor stopped for an administrator: [what to do](RECOVERY.md). To try the game without a service, run `ruby bin/yamimud-supervisor` in the folder instead. A unit with more protection, for a server set up with `shared/config`, is [contrib/yamimud-supervisor.service](../contrib/yamimud-supervisor.service).

## Open the ports

| Port | For |
|---|---|
| 4000 | Telnet and MUD clients |
| 4443 | the same, encrypted |
| 4080 | the web client, `http://YOUR-SERVER:4080/` |
| 4100 | the Studio; only from the server itself, so reach it through SSH: `ssh -L 4100:127.0.0.1:4100 YOUR-SERVER`, then `http://127.0.0.1:4100/` |

With `ufw`: `sudo ufw allow 4000/tcp`, and so on. On 4000 and 4080 passwords travel unencrypted. For a public game get a certificate ([TLS](PROTOCOLS.md)) and set `security.allow_plaintext_login: false`.

## Become owner

```sh
sudo cat /opt/yamimud/data/bootstrap_token
```

Log in, make an account and a character, and type `bootstrap` and the token. The names `yami`, `yamimud`, `system`, `new`, `quit`, `exit`, `everyone`, `someone` and `nobody` are reserved and cannot be names of accounts; a character may be called Yami.

## Update

1. Put the new release into `/opt/yamimud/deployment/engine/inbox/`. From a public repository, GitHub's own ZIP of it will do:

   ```sh
   sudo -u yamimud curl -L -o /opt/yamimud/deployment/engine/inbox/new.zip https://github.com/OWNER/REPOSITORY/archive/refs/heads/main.zip
   ```

2. In the game, as owner, one after the other, waiting for each to finish:

   ```
   update import new.zip
   update validate 1.1.7
   update hotboot 1.1.7
   ```

Nobody is disconnected. `update rollback --hotboot` goes back. Do not use `git pull` in the folder: the game runs from `releases/`, so it would change nothing but the copy that the first start was made from. Everything about updates is in [DEPLOYMENT.md](DEPLOYMENT.md).
