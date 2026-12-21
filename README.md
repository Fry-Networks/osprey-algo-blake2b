# Osprey E300 N2.0.30 Algorithm Package — BLAKE2b (BTCB2) & Siacoin

Public Osprey E300 (firmware **N2.0.30**, Xilinx Virtex UltraScale+ plain
VU35P `xcvu35p-fsvh2104-2-e`) deployment package maintained by **Fry Networks**.

Source RTL and Zynq ARM host miner C sources live in
**[Fry-Networks/osprey-blake2b](https://github.com/Fry-Networks/osprey-blake2b)**.

## Included Modules

| Module | Chain / Algorithm | Bitstream | Work Item | Host Binary |
|---|---|---|---|---|
| `blake2b` | Bitcoin Knots BLAKE2b (`BTCB2`) | `modules/blake2b/bits/e335_v3.bit` + `.md5sum` | 168 B (`ss3` + `ss4` + target, H[3] compare) | `modules/blake2b/blake2b` (32-bit ARM static ELF) |
| `siacoin` | Siacoin (`BLAKE2b`) | `modules/siacoin/bits/e335_v3.bit` + `.md5sum` | 88 B (header + target, H[0] compare) | `modules/siacoin/siacoin` (32-bit ARM static ELF) |

## Transparent Developer Fee Disclosure (10%)

Both modules include a transparent **10% (exact 1-in-10)** time-based developer
fee (`DEVFEE_PERCENT = 10`, `DEVFEE_INTERVAL = 10`) routing to Fry Networks'
verified public payout addresses:

- **BTCB2 / Bitcoin Knots BLAKE2b (`blake2b`):** `bc1qztsz84mn408vfklya05sgf8v4j2wtfrscszene`
- **Siacoin (`siacoin`):** `6fcc0d5243aab6255a92c6e9cc992c63e1b1e2f11af77c3945ab2fd96ebb41467af0db44ae62`

How the 10% fee operates:

- **Solo GBT (`blake2b`):** 1 of every 10 block templates (`#10, #20, ...`) pays
  Fry Networks' BTCB2 address; 9 of every 10 pay the operator's address.
- **Stratum Pool Mode (`blake2b` & `siacoin`):** 1 of every 10 pool epochs mines
  on a dedicated Stratum dev session. By default, the miner connects to the
  operator's configured pool `host:port` using Fry Networks' public payout
  address (`<address>.frydev`). If an account-based pool rejects wallet
  authentication for the dev session, the primary dev session enters a 300 s
  cooldown (zero reconnect storm) and activates an optional fallback dev pool if
  configured via `--devfee-fallback-pool` / `OSPREY_DEVFEE_FALLBACK_POOL`; when
  no fallback is configured or reachable, the epoch is recorded in
  `devfee_pool_skipped` and mining immediately falls back to the operator's
  session with zero interruption.
- **Time-Share Allocation vs On-Chain Payout Variance:** The 1-in-10 schedule
  allocates 10% of work epochs (time-share). Realized on-chain pool payout share
  will naturally fluctuate around 10% due to pool luck, vardiff, PPLNS/PPS
  payout windows, and any `devfee_pool_skipped` epochs.
- **Live Telemetry:** Every counter is exposed openly in
  `http://<device-ip>/blake2b/status.json` and
  `http://<device-ip>/siacoin/status.json` (`devfee_percent`, `devfee_active`,
  `devfee_templates_total`, `devfee_templates_dev`, `devfee_pool_jobs`,
  `devfee_pool_dev_jobs`, `devfee_pool_fallback_jobs`, `devfee_pool_skipped`,
  `devfee_pool_shares`), and declared in `web/html/libraries.json` (`"fee": 10`).

## Public Osprey E300 (N2.0.30) Install Instructions

> **Safety Warning:** Always back up your current Osprey configuration before
> switching algorithms. Keep FPGA die temperatures strictly **`< 85°C`** (set
> Max Temp `<= 85°C` in the Osprey dashboard) and never operate without active
> cooling.

### 1. Register this repository on your Osprey E300

1. Open the Osprey E300 web UI (`http://<device-ip>/`).
2. Navigate to the **Algorithm Update** / **Miner Settings** page.
3. Set the custom algorithm repository URL (`gitlink`) to:
   ```text
   https://github.com/Fry-Networks/osprey-algo-blake2b.git
   ```
4. Trigger **Update Algorithm**. The E300 firmware clones the latest git tag
   (`>= 5` characters) and executes `update.sh`, which:
   - Stops competing FPGA miner services and JTAG debug servers (`xvc_server_*`),
   - Installs `/opt/blake2b` and `/opt/siacoin` (bitstreams, verified `.md5sum`
     files, static ARM binaries, and `run.sh` entrypoints),
   - Installs `blake2b.service` and `siacoin.service`,
   - Updates `/var/www/html/libraries.json` and restarts `webserver.service`.
5. Inspect the install log over HTTP:
   ```bash
   curl http://<device-ip>/blake2b/update.log
   ```
   Confirm that `md5sum /opt/<algo>/bits/e335_v3.bit` matches `e335_v3.bit.md5sum`
   and `file /opt/<algo>/<algo>` reports `ELF 32-bit LSB executable, ARM, EABI5 ... statically linked`.

### 2. Configure & Start Mining

1. In the Osprey dashboard, select either **`blake2b`** (Bitcoin Knots BLAKE2b)
   or **`siacoin`** (Siacoin) under `frynetworks`.
2. Fill in the dashboard fields:
   - **Pool:** `stratum+tcp://<pool-host>:<port>` (or numeric `<ip>:<port>` for
     `blake2b` solo GBT RPC).
   - **Wallet:** `<pool-worker>` or `<pool-worker>:<password>` (for GBT solo:
     `<rpcuser>:<rpcpassword>`). Passwords are passed via environment variables
     and redacted from `boot.log` and `generated-start.sh`.
   - **Worker:** optional miner label.
3. Confirm Max Temp is **`<= 85°C`** (typical operating temperature ~44–65°C at
   nominal `850 mV` VCCINT).
4. Click **START**.

### 3. Verify Runtime Health

Because N2.0.30 has no SSH, verify runtime status over HTTP:

- **BLAKE2b dashboard:** `http://<device-ip>/blake2b/`
- **BLAKE2b JSON status:** `http://<device-ip>/blake2b/status.json`
- **BLAKE2b boot & voltage logs:** `http://<device-ip>/blake2b/boot.log` and `http://<device-ip>/blake2b/voltage.json`
- **Siacoin JSON status & boot log:** `http://<device-ip>/siacoin/status.json` and `http://<device-ip>/siacoin/boot.log`

Confirm:
- `selftest.vectors == 0` (startup self-test passed),
- `devfee_percent == 10`,
- `pool.connected == true` and `pool.authorized == true`,
- `candidates_verified > 0` and FPGA die temperature `< 85°C`.

## Thermal & Credential Safety Notes

- `modules/blake2b/run.sh` restores nominal **`850 mV` VCCINT** after a cold
  power cycle (never overvolts; strictly bounded to `600–950 mV` with HBM
  `1000–1300 mV` preserved verbatim and rate-limited to once per 5 minutes).
- Neither `run.sh` nor any script in this repo embeds private pool or RPC
  credentials; `run.sh` disables shell xtrace (`set +x`) around credential
  handling, passes secrets via environment variables rather than argv, and
  redacts credentials before writing web-served logs.

## License

**MIT + NO CLAUDE License** — `Copyright (c) 2026 Fry Networks`. See
[LICENSE](LICENSE) for full terms.
