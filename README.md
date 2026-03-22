# GreenCert — Renewable Energy Certificate Registry

A Clarity smart contract deployed on the Stacks blockchain that issues, tracks, transfers, and retires Renewable Energy Certificates (RECs). Each certificate represents one or more megawatt-hours (MWh) of verified renewable electricity generation. The registry enforces a strict meter-read-to-certificate pipeline to eliminate double-counting.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Roles](#roles)
  - [Certificate Lifecycle](#certificate-lifecycle)
  - [Double-Count Prevention](#double-count-prevention)
- [Energy Source Types](#energy-source-types)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Admin Functions](#admin-functions)
  - [Generator Registration](#generator-registration)
  - [Meter Management](#meter-management)
  - [Meter Readings](#meter-readings)
  - [Verification](#verification)
  - [Certificate Issuance](#certificate-issuance)
  - [Certificate Transfer](#certificate-transfer)
  - [Certificate Retirement](#certificate-retirement)
  - [Read-Only Queries](#read-only-queries)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## Overview

GreenCert implements an on-chain renewable energy certificate registry. Electricity generators register their facilities and meter devices, submit periodic meter readings, and request that an independent verifier attest to the accuracy of each reading. Once a reading is verified, the generator may mint a REC backed by that reading. RECs can be transferred to any holder and are permanently retired when the underlying renewable attribute is claimed.

The entire lifecycle — from meter registration through certificate retirement — is recorded on-chain, providing a transparent and tamper-evident audit trail without relying on a central authority.

---

## Features

- **Generator registration** — Any Stacks principal may register a renewable energy facility with name, location, source type, and installed capacity.
- **Meter device management** — Generators register one or more physical meter devices. Each meter tracks its own serial number, cumulative MWh, and last read block.
- **Meter readings with consistency checks** — Generators submit readings that must satisfy two arithmetic invariants: the delta must equal the difference between the new and previous cumulative values, and no two readings may share the same block height on the same meter.
- **Independent verification** — Contract-owner-approved verifiers independently attest to submitted readings. A verifier cannot verify a reading they themselves submitted.
- **One-reading-one-certificate enforcement** — Each verified meter reading may back at most one certificate, recorded in the `reading-cert-issued` map.
- **Certificate transfer** — Active certificates may be freely transferred between principals, with every transfer appended to an immutable per-certificate transfer log.
- **Certificate retirement** — Holders permanently retire certificates to claim the renewable energy attribute. Retired MWh are subtracted from the holder's balance and the global active pool.
- **Administrative revocation** — The contract owner may revoke a certificate where fraud or data error is detected, removing the MWh from the holder's balance.
- **Registry statistics** — A single read-only call surfaces total certificates ever issued, total MWh issued, total MWh retired, total MWh currently active, and total meters registered.

---

## Architecture

### Roles

| Role | Description |
|---|---|
| Contract Owner | The principal that deployed the contract. Manages verifier whitelist and may revoke certificates. |
| Verifier | A contract-owner-approved principal authorised to attest meter readings. Tracked with per-verifier verification counts. |
| Generator | A registered renewable energy facility. Owns meters and submits readings. Mints RECs against verified readings. |
| Certificate Holder | Any principal that owns one or more active RECs. May transfer or retire certificates. |

### Certificate Lifecycle

```
register-generator
      |
      v
register-meter
      |
      v
submit-meter-reading    <-- generator submits delta + cumulative
      |
      v
verify-meter-reading    <-- independent verifier attests the reading
      |
      v
issue-certificate       <-- generator mints REC backed by verified reading
      |
      v
transfer-certificate    <-- optional: current owner transfers to another holder
      |
      v
retire-certificate      <-- holder permanently retires the REC
      |
     (or)
revoke-certificate      <-- contract owner revokes on evidence of fraud
```

### Double-Count Prevention

Two independent guards prevent a single generation event from producing more than one certificate:

1. **Reading-level guard** — The map `reading-cert-issued` is keyed on `(meter-id, read-block)`. `issue-certificate` asserts that no entry exists before writing one, making a second issuance against the same reading impossible.
2. **Arithmetic consistency** — `submit-meter-reading` requires that `cumulative-mwh - previous-cumulative == mwh-delta`, so a generator cannot fabricate an inflated delta.

---

## Energy Source Types

| Constant | Value | Source |
|---|---|---|
| `SOURCE-SOLAR` | `u1` | Solar photovoltaic or thermal |
| `SOURCE-WIND` | `u2` | Wind |
| `SOURCE-HYDRO` | `u3` | Hydroelectric |
| `SOURCE-GEO` | `u4` | Geothermal |
| `SOURCE-BIOMASS` | `u5` | Biomass |

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | `u100` | Caller is not permitted to perform this action |
| `ERR-ALREADY-REGISTERED` | `u101` | Generator principal is already registered |
| `ERR-NOT-FOUND` | `u102` | Requested record does not exist |
| `ERR-ALREADY-CLAIMED` | `u103` | A certificate has already been issued for this reading |
| `ERR-ALREADY-RETIRED` | `u104` | Certificate has already been retired |
| `ERR-INVALID-AMOUNT` | `u105` | Numeric argument is zero or out of range |
| `ERR-NOT-VERIFIED` | `u106` | Meter reading has not been verified yet |
| `ERR-METER-ALREADY-EXISTS` | `u107` | Meter serial already registered |
| `ERR-METER-NOT-FOUND` | `u108` | Meter ID does not exist |
| `ERR-DUPLICATE-METER-READ` | `u109` | A reading for this meter already exists at this block height |
| `ERR-INVALID-READ` | `u110` | Cumulative or delta values are arithmetically inconsistent |
| `ERR-NOT-PENDING` | `u111` | Reading has already been verified |
| `ERR-ALREADY-VERIFIER` | `u112` | Principal is already in the verifier registry |
| `ERR-NOT-VERIFIER` | `u113` | Principal is not a registered verifier |
| `ERR-SELF-VERIFY` | `u114` | Verifier cannot attest their own submitted reading |
| `ERR-CERT-NOT-ACTIVE` | `u115` | Certificate is not in active status |
| `ERR-INSUFFICIENT-BALANCE` | `u116` | Holder's MWh balance is too low for the requested operation |

---

## Contract Functions

### Admin Functions

#### `add-verifier`

```clarity
(define-public (add-verifier (verifier principal) (name (string-ascii 64))))
```

Registers a new approved verifier. Only the contract owner may call this. Fails with `ERR-ALREADY-VERIFIER` if the principal is already in the verifier map.

| Parameter | Type | Description |
|---|---|---|
| `verifier` | `principal` | Stacks address to whitelist as a verifier |
| `name` | `string-ascii 64` | Human-readable organisation name |

Returns `(ok true)` on success.

---

#### `deactivate-verifier`

```clarity
(define-public (deactivate-verifier (verifier principal)))
```

Marks an existing verifier as inactive, preventing them from attesting further readings. Only the contract owner may call this.

| Parameter | Type | Description |
|---|---|---|
| `verifier` | `principal` | Address of the verifier to deactivate |

Returns `(ok true)` on success. Fails with `ERR-NOT-VERIFIER` if the address is not in the verifier map.

---

#### `reactivate-verifier`

```clarity
(define-public (reactivate-verifier (verifier principal)))
```

Restores an inactive verifier to active status. Only the contract owner may call this.

| Parameter | Type | Description |
|---|---|---|
| `verifier` | `principal` | Address of the verifier to reactivate |

Returns `(ok true)` on success. Fails with `ERR-NOT-VERIFIER` if the address is not in the verifier map.

---

#### `revoke-certificate`

```clarity
(define-public (revoke-certificate (cert-id uint)))
```

Sets an active certificate to `STATUS-REVOKED` and removes its MWh from the current holder's balance. Intended for use when fraud or metering error is discovered after issuance. Only the contract owner may call this.

| Parameter | Type | Description |
|---|---|---|
| `cert-id` | `uint` | ID of the certificate to revoke |

Returns `(ok true)` on success. Fails with `ERR-NOT-FOUND` if the certificate does not exist, or `ERR-CERT-NOT-ACTIVE` if it is not currently active.

---

### Generator Registration

#### `register-generator`

```clarity
(define-public (register-generator
    (name        (string-ascii 64))
    (location    (string-ascii 128))
    (source-type uint)
    (capacity-kw uint)))
```

Registers the calling principal as a new renewable energy generator. Each principal may only register once.

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | Facility name |
| `location` | `string-ascii 128` | Physical location or geographic identifier |
| `source-type` | `uint` | One of the `SOURCE-*` constants (`u1`–`u5`) |
| `capacity-kw` | `uint` | Installed generation capacity in kilowatts (must be greater than zero) |

Returns `(ok true)` on success. Fails with `ERR-ALREADY-REGISTERED` if the caller is already registered, `ERR-INVALID-AMOUNT` if `source-type` is out of range or `capacity-kw` is zero.

---

#### `update-generator`

```clarity
(define-public (update-generator
    (name        (string-ascii 64))
    (location    (string-ascii 128))
    (capacity-kw uint)))
```

Updates the name, location, and capacity of the calling generator's facility record. Source type cannot be changed after registration.

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | New facility name |
| `location` | `string-ascii 128` | New location string |
| `capacity-kw` | `uint` | Updated installed capacity in kilowatts |

Returns `(ok true)` on success. Fails with `ERR-NOT-FOUND` if the caller is not registered, or `ERR-INVALID-AMOUNT` if `capacity-kw` is zero.

---

### Meter Management

#### `register-meter`

```clarity
(define-public (register-meter (serial (string-ascii 32))))
```

Registers a new meter device under the calling generator. Assigns a unique auto-incremented `meter-id` and appends the meter to the generator's indexed list.

| Parameter | Type | Description |
|---|---|---|
| `serial` | `string-ascii 32` | Physical meter serial number |

Returns `(ok meter-id)` where `meter-id` is the newly assigned identifier. Fails with `ERR-NOT-FOUND` if the caller is not a registered generator.

---

#### `deactivate-meter`

```clarity
(define-public (deactivate-meter (meter-id uint)))
```

Sets a meter to inactive. The calling principal must be the meter's registered owner.

| Parameter | Type | Description |
|---|---|---|
| `meter-id` | `uint` | ID of the meter to deactivate |

Returns `(ok true)` on success. Fails with `ERR-METER-NOT-FOUND` if the meter does not exist, or `ERR-NOT-AUTHORIZED` if the caller does not own the meter.

---

### Meter Readings

#### `submit-meter-reading`

```clarity
(define-public (submit-meter-reading
    (meter-id       uint)
    (mwh-delta      uint)
    (cumulative-mwh uint)))
```

Submits a new meter reading for a meter owned by the caller. The reading is stored in a pending-verification state and updates the meter's cumulative total and last-read block. Enforces two consistency invariants:

- `cumulative-mwh >= meter.cumulative-mwh`
- `cumulative-mwh - meter.cumulative-mwh == mwh-delta`

A duplicate reading at the same block height is rejected.

| Parameter | Type | Description |
|---|---|---|
| `meter-id` | `uint` | ID of the meter being read |
| `mwh-delta` | `uint` | Net new MWh generated since the last reading |
| `cumulative-mwh` | `uint` | Total lifetime MWh on this meter including the new generation |

Returns `(ok stacks-block-height)` (the block at which the reading was recorded). Fails with `ERR-METER-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND` (inactive meter), `ERR-INVALID-AMOUNT`, `ERR-INVALID-READ`, or `ERR-DUPLICATE-METER-READ`.

---

### Verification

#### `verify-meter-reading`

```clarity
(define-public (verify-meter-reading (meter-id uint) (read-block uint)))
```

Called by an active approved verifier to attest that a submitted meter reading is legitimate. A verifier may not attest a reading they submitted themselves. Increments the verifier's `certs-verified` counter on success.

| Parameter | Type | Description |
|---|---|---|
| `meter-id` | `uint` | ID of the meter whose reading is being verified |
| `read-block` | `uint` | Block height at which the reading was submitted |

Returns `(ok true)` on success. Fails with `ERR-NOT-VERIFIER`, `ERR-NOT-FOUND`, `ERR-NOT-PENDING` (already verified), or `ERR-SELF-VERIFY`.

---

### Certificate Issuance

#### `issue-certificate`

```clarity
(define-public (issue-certificate
    (meter-id      uint)
    (read-block    uint)
    (vintage-start uint)
    (vintage-end   uint)))
```

Mints a new Renewable Energy Certificate backed by a specific verified meter reading. Only the generator that owns the meter may call this. Each reading may back at most one certificate. The MWh value is taken directly from `mwh-delta` in the associated reading. The mint event is recorded in the certificate's transfer log as a transfer from the contract owner to the generator.

| Parameter | Type | Description |
|---|---|---|
| `meter-id` | `uint` | ID of the meter associated with the reading |
| `read-block` | `uint` | Block height of the verified meter reading |
| `vintage-start` | `uint` | Block height representing the start of the generation period |
| `vintage-end` | `uint` | Block height representing the end of the generation period (must be greater than `vintage-start`) |

Returns `(ok cert-id)` where `cert-id` is the newly issued certificate identifier. Fails with `ERR-METER-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-NOT-FOUND`, `ERR-ALREADY-CLAIMED`, `ERR-INVALID-AMOUNT`, or `ERR-NOT-VERIFIED`.

---

### Certificate Transfer

#### `transfer-certificate`

```clarity
(define-public (transfer-certificate (cert-id uint) (recipient principal)))
```

Transfers ownership of an active certificate from the caller to another principal. Updates both parties' MWh balances and appends an entry to the certificate's transfer log. A self-transfer is rejected.

| Parameter | Type | Description |
|---|---|---|
| `cert-id` | `uint` | ID of the certificate to transfer |
| `recipient` | `principal` | Stacks address of the new owner |

Returns `(ok true)` on success. Fails with `ERR-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-CERT-NOT-ACTIVE`, `ERR-INVALID-AMOUNT` (self-transfer), or `ERR-INSUFFICIENT-BALANCE`.

---

### Certificate Retirement

#### `retire-certificate`

```clarity
(define-public (retire-certificate (cert-id uint) (reason (string-ascii 128))))
```

Permanently retires an active certificate, removing its MWh from the holder's balance and adding to the global `total-mwh-retired` counter. The certificate status is set to `STATUS-RETIRED` and the retirement metadata (principal, block, reason) is stored on the certificate record. Retirement is irreversible.

| Parameter | Type | Description |
|---|---|---|
| `cert-id` | `uint` | ID of the certificate to retire |
| `reason` | `string-ascii 128` | Free-text statement of the retirement purpose (e.g., regulatory compliance claim) |

Returns `(ok true)` on success. Fails with `ERR-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-CERT-NOT-ACTIVE`, or `ERR-INSUFFICIENT-BALANCE`.

---

### Read-Only Queries

All read-only functions are free to call and do not require a transaction.

| Function | Parameters | Returns |
|---|---|---|
| `get-certificate` | `cert-id uint` | Full certificate record or `none` |
| `get-generator` | `generator principal` | Generator facility record or `none` |
| `get-meter` | `meter-id uint` | Meter device record or `none` |
| `get-meter-reading` | `meter-id uint`, `read-block uint` | Meter reading record or `none` |
| `get-verifier` | `verifier principal` | Verifier record or `none` |
| `get-balance` | `holder principal` | Active MWh balance as `uint` |
| `get-registry-stats` | — | Aggregate registry statistics (see below) |
| `is-reading-used` | `meter-id uint`, `read-block uint` | `true` if a certificate has been issued for this reading |
| `get-cert-for-reading` | `meter-id uint`, `read-block uint` | `{ cert-id }` record or `none` |
| `get-transfer` | `cert-id uint`, `index uint` | Transfer log entry or `none` |
| `get-transfer-count` | `cert-id uint` | Number of transfer log entries for the certificate |
| `get-generator-meter-count` | `generator principal` | Number of meters registered to the generator |
| `get-generator-meter-at` | `generator principal`, `index uint` | `{ meter-id }` record or `none` |
| `is-verifier` | `addr principal` | `true` if the address is an active verifier |
| `is-generator` | `addr principal` | `true` if the address is an active generator |

#### `get-registry-stats` response shape

```clarity
{
  total-certs-ever:  uint,   ;; total certificates ever minted
  total-mwh-issued:  uint,   ;; cumulative MWh across all issued certs
  total-mwh-retired: uint,   ;; cumulative MWh retired
  total-mwh-active:  uint,   ;; MWh currently in active circulation
  total-meters-ever: uint,   ;; total meters ever registered
  current-block:     uint    ;; current Stacks block height
}
```

---

## Data Structures

### `generators` map

| Field | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | Facility name |
| `location` | `string-ascii 128` | Location or geographic identifier |
| `source-type` | `uint` | Energy source constant |
| `capacity-kw` | `uint` | Installed capacity in kilowatts |
| `registered-at` | `uint` | Block height of registration |
| `active` | `bool` | Whether the generator is active |

### `meters` map

| Field | Type | Description |
|---|---|---|
| `owner` | `principal` | Generator that owns this meter |
| `serial` | `string-ascii 32` | Physical serial number |
| `installed-at` | `uint` | Block height of installation |
| `active` | `bool` | Whether the meter is active |
| `last-read-block` | `uint` | Block height of the most recent reading |
| `cumulative-mwh` | `uint` | Lifetime cumulative MWh recorded |

### `meter-readings` map

| Field | Type | Description |
|---|---|---|
| `submitted-by` | `principal` | Generator that submitted the reading |
| `mwh-delta` | `uint` | Net new MWh since the prior reading |
| `cumulative-mwh` | `uint` | Total cumulative MWh at time of reading |
| `submitted-at` | `uint` | Block height of submission |
| `verified` | `bool` | Whether a verifier has attested this reading |
| `verified-by` | `(optional principal)` | Verifier that attested the reading |
| `verified-at` | `(optional uint)` | Block height of verification |

### `certificates` map

| Field | Type | Description |
|---|---|---|
| `generator` | `principal` | Original issuing generator |
| `meter-id` | `uint` | Source meter |
| `read-block` | `uint` | Block height of the backing reading |
| `mwh` | `uint` | MWh represented by this certificate |
| `source-type` | `uint` | Energy source constant |
| `vintage-start` | `uint` | Generation period start block |
| `vintage-end` | `uint` | Generation period end block |
| `issued-at` | `uint` | Block height of issuance |
| `status` | `uint` | `u0` pending / `u1` active / `u2` retired / `u3` revoked |
| `owner` | `principal` | Current certificate holder |
| `retired-by` | `(optional principal)` | Principal that retired the certificate |
| `retired-at` | `(optional uint)` | Block height of retirement |
| `retire-reason` | `(optional string-ascii 128)` | Stated reason for retirement |

---

## Installation

### Prerequisites

- [Node.js](https://nodejs.org) v18 or later
- [Clarinet](https://github.com/hirosystems/clarinet) v2 or later

Install Clarinet via the install script:

```bash
curl -L https://install.clarinet.dev | sh
```

Verify the installation:

```bash
clarinet --version
```

### Project setup

Clone the repository and initialise the Clarinet project:

```bash
git clone https://github.com/your-org/greencert.git
cd greencert
```

Confirm the project structure matches the expected Clarinet layout:

```
greencert/
  Clarinet.toml
  contracts/
    greencert.clar
  tests/
    greencert.test.ts
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

Clarinet.toml should declare the contract:

```toml
[project]
name = "greencert"
authors = []

[contracts.greencert]
path = "contracts/greencert.clar"
clarity_version = 3
epoch = "3.0"
```

---

## Testing

Run the full test suite in the Clarinet sandbox:

```bash
clarinet test
```

Run tests with code coverage:

```bash
clarinet test --coverage
```

Launch an interactive console to call functions manually:

```bash
clarinet console
```

Example console session:

```clarity
;; register a generator
(contract-call? .greencert register-generator "Solar Farm Alpha" "Nevada, USA" u1 u5000)

;; register a meter
(contract-call? .greencert register-meter "SN-00123456")

;; submit a reading (meter-id 1, delta 10 MWh, cumulative 10 MWh)
(contract-call? .greencert submit-meter-reading u1 u10 u10)

;; verify the reading as an approved verifier
(contract-call? .greencert verify-meter-reading u1 stacks-block-height)

;; issue a certificate
(contract-call? .greencert issue-certificate u1 stacks-block-height u100 u200)

;; query the certificate
(contract-call? .greencert get-certificate u1)

;; query registry stats
(contract-call? .greencert get-registry-stats)
```

---

## Deployment

### Devnet (local)

Start a local Devnet node with Clarinet:

```bash
clarinet integrate
```

This spins up a local Stacks chain, Bitcoin node, and the Stacks API. The contract is automatically deployed to the `deployer` account configured in `settings/Devnet.toml`.

### Testnet

1. Fund a Stacks testnet account from the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Add your deployer credentials to `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty-four word mnemonic phrase here"
```

3. Deploy using the Clarinet deployment plan:

```bash
clarinet deployments apply --testnet
```

Alternatively, deploy directly with the Stacks CLI:

```bash
stx deploy_contract greencert contracts/greencert.clar \
  --testnet \
  --fee 5000 \
  --privateKey <YOUR_PRIVATE_KEY>
```

### Mainnet

1. Generate a fresh deployer wallet and fund it with enough STX to cover transaction fees.

2. Update `settings/Mainnet.toml` with your deployer mnemonic (never commit credentials to version control).

3. Apply the mainnet deployment plan:

```bash
clarinet deployments apply --mainnet
```

4. After deployment, record the contract identifier (`deployer-address.greencert`) and call `add-verifier` from the deployer address to whitelist at least one approved verifier before generators begin registering.

---

## Security Considerations

- **Contract owner key** — The deployer address is stored as `CONTRACT-OWNER` at deploy time and cannot be changed. Protect the deployer private key with hardware or multi-sig custody.
- **Verifier trust** — Verifiers are the sole gatekeepers of reading authenticity. Whitelist only organisations with independent access to metering infrastructure. Compromised verifiers can be deactivated immediately via `deactivate-verifier`.
- **Self-verification prevention** — The `ERR-SELF-VERIFY` guard ensures the entity that submitted a reading cannot also attest it. A minimum of two distinct principals (one generator, one verifier) must cooperate to issue any certificate.
- **Arithmetic overflow** — Clarity's native unsigned integer arithmetic will cause a transaction to abort on overflow, providing automatic protection against wrapping bugs in cumulative MWh counters.
- **No STX transfers** — The contract holds no STX or SIP-010 tokens. RECs are represented entirely as on-chain state, eliminating token custody risk.
- **Retirement is irreversible** — Once retired, a certificate's status cannot be changed back to active. Verify the correct `cert-id` before calling `retire-certificate`.
- **Revocation is final** — Similarly, a revoked certificate cannot be reinstated. The contract owner should apply revocation only after thorough investigation.