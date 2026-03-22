;; GreenCert - Renewable Energy Certificate Registry
;; Tracks megawatt-hour generation records verified against meter data
;; to prevent double-counting of renewable energy certificates (RECs).

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED         (err u100))
(define-constant ERR-ALREADY-REGISTERED     (err u101))
(define-constant ERR-NOT-FOUND              (err u102))
(define-constant ERR-ALREADY-CLAIMED        (err u103))
(define-constant ERR-ALREADY-RETIRED        (err u104))
(define-constant ERR-INVALID-AMOUNT         (err u105))
(define-constant ERR-NOT-VERIFIED           (err u106))
(define-constant ERR-METER-ALREADY-EXISTS   (err u107))
(define-constant ERR-METER-NOT-FOUND        (err u108))
(define-constant ERR-DUPLICATE-METER-READ   (err u109))
(define-constant ERR-INVALID-READ           (err u110))
(define-constant ERR-NOT-PENDING            (err u111))
(define-constant ERR-ALREADY-VERIFIER       (err u112))
(define-constant ERR-NOT-VERIFIER           (err u113))
(define-constant ERR-SELF-VERIFY            (err u114))
(define-constant ERR-CERT-NOT-ACTIVE        (err u115))
(define-constant ERR-INSUFFICIENT-BALANCE   (err u116))

;; Certificate status values
(define-constant STATUS-PENDING  u0)
(define-constant STATUS-ACTIVE   u1)
(define-constant STATUS-RETIRED  u2)
(define-constant STATUS-REVOKED  u3)

;; Energy source type codes
(define-constant SOURCE-SOLAR   u1)
(define-constant SOURCE-WIND    u2)
(define-constant SOURCE-HYDRO   u3)
(define-constant SOURCE-GEO     u4)  ;; geothermal
(define-constant SOURCE-BIOMASS u5)

;; ============================================================
;; DATA MAPS AND VARS
;; ============================================================

;; Global counters
(define-data-var next-cert-id      uint u1)
(define-data-var next-meter-id     uint u1)
(define-data-var total-mwh-issued  uint u0)
(define-data-var total-mwh-retired uint u0)

;; Approved verifiers - only verifiers can attest meter readings
(define-map verifiers
  { verifier: principal }
  {
    name:            (string-ascii 64),
    active:          bool,
    added-at:        uint,
    certs-verified:  uint
  }
)

;; Generator facilities - entities that produce renewable energy
(define-map generators
  { generator-id: principal }
  {
    name:          (string-ascii 64),
    location:      (string-ascii 128),
    source-type:   uint,    ;; one of the SOURCE-* constants
    capacity-kw:   uint,    ;; installed capacity in kilowatts
    registered-at: uint,
    active:        bool
  }
)

;; Meter devices associated with a generator
(define-map meters
  { meter-id: uint }
  {
    owner:           principal,
    serial:          (string-ascii 32),
    installed-at:    uint,
    active:          bool,
    last-read-block: uint,
    cumulative-mwh:  uint   ;; cumulative MWh recorded by this meter
  }
)

;; Meter count per generator (used to index generator-meter-index)
(define-map generator-meter-count
  { generator: principal }
  { count: uint }
)

;; Lookup meter-id by generator + index
(define-map generator-meter-index
  { generator: principal, index: uint }
  { meter-id: uint }
)

;; Meter readings submitted by generators, verified by verifiers
(define-map meter-readings
  { meter-id: uint, read-block: uint }
  {
    submitted-by:   principal,
    mwh-delta:      uint,    ;; net new MWh since last reading
    cumulative-mwh: uint,    ;; total cumulative MWh at time of reading
    submitted-at:   uint,
    verified:       bool,
    verified-by:    (optional principal),
    verified-at:    (optional uint)
  }
)

;; Renewable Energy Certificates
(define-map certificates
  { cert-id: uint }
  {
    generator:      principal,
    meter-id:       uint,
    read-block:     uint,       ;; the meter reading this cert is based on
    mwh:            uint,       ;; megawatt-hours represented
    source-type:    uint,
    vintage-start:  uint,       ;; block height - generation period start
    vintage-end:    uint,       ;; block height - generation period end
    issued-at:      uint,
    status:         uint,       ;; one of the STATUS-* constants
    owner:          principal,
    retired-by:     (optional principal),
    retired-at:     (optional uint),
    retire-reason:  (optional (string-ascii 128))
  }
)

;; Certificate balances per holder (tracks MWh in active certs)
(define-map cert-balances
  { holder: principal }
  { active-mwh: uint }
)

;; Prevent double-counting: each (meter-id, read-block) pair may mint at most one cert
(define-map reading-cert-issued
  { meter-id: uint, read-block: uint }
  { cert-id: uint }
)

;; Transfer log entry count per cert
(define-map cert-transfer-count
  { cert-id: uint }
  { count: uint }
)

;; Transfer log entries
(define-map cert-transfers
  { cert-id: uint, index: uint }
  {
    from:  principal,
    to:    principal,
    block: uint
  }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-active-verifier (addr principal))
  (match (map-get? verifiers { verifier: addr })
    v    (get active v)
    false
  )
)

(define-private (is-registered-generator (addr principal))
  (match (map-get? generators { generator-id: addr })
    g    (get active g)
    false
  )
)

(define-private (get-cert-balance (holder principal))
  (default-to u0
    (get active-mwh (map-get? cert-balances { holder: holder }))
  )
)

(define-private (add-cert-balance (holder principal) (mwh uint))
  (let ((current (get-cert-balance holder)))
    (map-set cert-balances { holder: holder }
      { active-mwh: (+ current mwh) }
    )
  )
)

(define-private (sub-cert-balance (holder principal) (mwh uint))
  (let ((current (get-cert-balance holder)))
    (asserts! (>= current mwh) ERR-INSUFFICIENT-BALANCE)
    (ok (map-set cert-balances { holder: holder }
          { active-mwh: (- current mwh) }
        ))
  )
)

(define-private (log-transfer (cert-id uint) (from principal) (to principal))
  (let (
    (count (default-to u0
              (get count (map-get? cert-transfer-count { cert-id: cert-id }))))
  )
    (map-set cert-transfers
      { cert-id: cert-id, index: count }
      { from: from, to: to, block: stacks-block-height }
    )
    (map-set cert-transfer-count { cert-id: cert-id } { count: (+ count u1) })
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Add a new approved verifier
(define-public (add-verifier (verifier principal) (name (string-ascii 64)))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? verifiers { verifier: verifier })) ERR-ALREADY-VERIFIER)
    (ok (map-set verifiers { verifier: verifier }
          {
            name:           name,
            active:         true,
            added-at:       stacks-block-height,
            certs-verified: u0
          }
        ))
  )
)

;; Deactivate a verifier
(define-public (deactivate-verifier (verifier principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? verifiers { verifier: verifier })
      v   (ok (map-set verifiers { verifier: verifier }
                (merge v { active: false })))
      ERR-NOT-VERIFIER
    )
  )
)

;; Reactivate a previously deactivated verifier
(define-public (reactivate-verifier (verifier principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? verifiers { verifier: verifier })
      v   (ok (map-set verifiers { verifier: verifier }
                (merge v { active: true })))
      ERR-NOT-VERIFIER
    )
  )
)

;; Revoke a certificate in cases of detected fraud or data error
(define-public (revoke-certificate (cert-id uint))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? certificates { cert-id: cert-id })
      cert (begin
        (asserts! (is-eq (get status cert) STATUS-ACTIVE) ERR-CERT-NOT-ACTIVE)
        (try! (sub-cert-balance (get owner cert) (get mwh cert)))
        (ok (map-set certificates { cert-id: cert-id }
              (merge cert { status: STATUS-REVOKED })
            ))
      )
      ERR-NOT-FOUND
    )
  )
)

;; ============================================================
;; GENERATOR REGISTRATION
;; ============================================================

;; Register the calling principal as a new renewable energy generator
(define-public (register-generator
    (name        (string-ascii 64))
    (location    (string-ascii 128))
    (source-type uint)
    (capacity-kw uint))
  (begin
    (asserts! (is-none (map-get? generators { generator-id: tx-sender })) ERR-ALREADY-REGISTERED)
    (asserts! (and (>= source-type SOURCE-SOLAR) (<= source-type SOURCE-BIOMASS)) ERR-INVALID-AMOUNT)
    (asserts! (> capacity-kw u0) ERR-INVALID-AMOUNT)
    (ok (map-set generators { generator-id: tx-sender }
          {
            name:          name,
            location:      location,
            source-type:   source-type,
            capacity-kw:   capacity-kw,
            registered-at: stacks-block-height,
            active:        true
          }
        ))
  )
)

;; Update generator metadata (only the registered generator itself)
(define-public (update-generator
    (name        (string-ascii 64))
    (location    (string-ascii 128))
    (capacity-kw uint))
  (begin
    (asserts! (> capacity-kw u0) ERR-INVALID-AMOUNT)
    (match (map-get? generators { generator-id: tx-sender })
      g   (ok (map-set generators { generator-id: tx-sender }
                (merge g { name: name, location: location, capacity-kw: capacity-kw })))
      ERR-NOT-FOUND
    )
  )
)

;; ============================================================
;; METER MANAGEMENT
;; ============================================================

;; Register a new meter device for the calling generator
(define-public (register-meter (serial (string-ascii 32)))
  (let (
    (meter-id  (var-get next-meter-id))
    (gen-count (default-to u0
                  (get count (map-get? generator-meter-count { generator: tx-sender }))))
  )
    (asserts! (is-registered-generator tx-sender) ERR-NOT-FOUND)
    (map-set meters { meter-id: meter-id }
      {
        owner:           tx-sender,
        serial:          serial,
        installed-at:    stacks-block-height,
        active:          true,
        last-read-block: stacks-block-height,
        cumulative-mwh:  u0
      }
    )
    (map-set generator-meter-index
      { generator: tx-sender, index: gen-count }
      { meter-id: meter-id }
    )
    (map-set generator-meter-count
      { generator: tx-sender }
      { count: (+ gen-count u1) }
    )
    (var-set next-meter-id (+ meter-id u1))
    (ok meter-id)
  )
)

;; Deactivate a meter owned by the calling generator
(define-public (deactivate-meter (meter-id uint))
  (match (map-get? meters { meter-id: meter-id })
    m   (begin
          (asserts! (is-eq (get owner m) tx-sender) ERR-NOT-AUTHORIZED)
          (ok (map-set meters { meter-id: meter-id }
                (merge m { active: false })))
        )
    ERR-METER-NOT-FOUND
  )
)

;; ============================================================
;; METER READINGS
;; ============================================================

;; Submit a new meter reading (generator only).
;; mwh-delta      - net new MWh generated since the last reading
;; cumulative-mwh - total lifetime MWh on this meter (used for cross-check)
(define-public (submit-meter-reading
    (meter-id       uint)
    (mwh-delta      uint)
    (cumulative-mwh uint))
  (match (map-get? meters { meter-id: meter-id })
    m (begin
        (asserts! (is-eq (get owner m) tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (get active m) ERR-NOT-FOUND)
        (asserts! (> mwh-delta u0) ERR-INVALID-AMOUNT)
        ;; new cumulative must be >= the meter's stored cumulative
        (asserts! (>= cumulative-mwh (get cumulative-mwh m)) ERR-INVALID-READ)
        ;; the delta must equal the difference in cumulative values
        (asserts! (is-eq (- cumulative-mwh (get cumulative-mwh m)) mwh-delta) ERR-INVALID-READ)
        ;; prevent duplicate reading at the same block height
        (asserts!
          (is-none (map-get? meter-readings { meter-id: meter-id, read-block: stacks-block-height }))
          ERR-DUPLICATE-METER-READ
        )
        (map-set meter-readings
          { meter-id: meter-id, read-block: stacks-block-height }
          {
            submitted-by:   tx-sender,
            mwh-delta:      mwh-delta,
            cumulative-mwh: cumulative-mwh,
            submitted-at:   stacks-block-height,
            verified:       false,
            verified-by:    none,
            verified-at:    none
          }
        )
        ;; update meter state
        (map-set meters { meter-id: meter-id }
          (merge m {
            last-read-block: stacks-block-height,
            cumulative-mwh:  cumulative-mwh
          })
        )
        (ok stacks-block-height)
      )
    ERR-METER-NOT-FOUND
  )
)

;; ============================================================
;; VERIFICATION
;; ============================================================

;; An approved verifier attests that a submitted meter reading is legitimate.
;; Verifiers cannot verify readings they submitted themselves.
(define-public (verify-meter-reading (meter-id uint) (read-block uint))
  (begin
    (asserts! (is-active-verifier tx-sender) ERR-NOT-VERIFIER)
    (match (map-get? meter-readings { meter-id: meter-id, read-block: read-block })
      reading (begin
        (asserts! (not (get verified reading)) ERR-NOT-PENDING)
        (asserts! (not (is-eq tx-sender (get submitted-by reading))) ERR-SELF-VERIFY)
        (map-set meter-readings
          { meter-id: meter-id, read-block: read-block }
          (merge reading {
            verified:    true,
            verified-by: (some tx-sender),
            verified-at: (some stacks-block-height)
          })
        )
        ;; increment verifier stats
        (match (map-get? verifiers { verifier: tx-sender })
          v  (map-set verifiers { verifier: tx-sender }
               (merge v { certs-verified: (+ (get certs-verified v) u1) }))
          false
        )
        (ok true)
      )
      ERR-NOT-FOUND
    )
  )
)

;; ============================================================
;; CERTIFICATE ISSUANCE
;; ============================================================

;; Issue a Renewable Energy Certificate backed by a verified meter reading.
;; Only the generator that owns the meter may call this.
;; Each meter reading may back at most one certificate (double-count prevention).
(define-public (issue-certificate
    (meter-id      uint)
    (read-block    uint)
    (vintage-start uint)
    (vintage-end   uint))
  (let (
    (cert-id (var-get next-cert-id))
  )
    (match (map-get? meters { meter-id: meter-id })
      m (begin
          (asserts! (is-eq (get owner m) tx-sender) ERR-NOT-AUTHORIZED)
          (asserts! (is-registered-generator tx-sender) ERR-NOT-FOUND)
          ;; reject if a cert was already issued for this reading
          (asserts!
            (is-none (map-get? reading-cert-issued { meter-id: meter-id, read-block: read-block }))
            ERR-ALREADY-CLAIMED
          )
          (asserts! (> vintage-start u0) ERR-INVALID-AMOUNT)
          (asserts! (> vintage-end vintage-start) ERR-INVALID-AMOUNT)
          (match (map-get? meter-readings { meter-id: meter-id, read-block: read-block })
            reading (begin
              (asserts! (get verified reading) ERR-NOT-VERIFIED)
              (asserts! (is-eq (get submitted-by reading) tx-sender) ERR-NOT-AUTHORIZED)
              (let (
                (mwh (get mwh-delta reading))
                (gen (unwrap! (map-get? generators { generator-id: tx-sender }) ERR-NOT-FOUND))
              )
                ;; lock this reading so it cannot back another certificate
                (map-set reading-cert-issued
                  { meter-id: meter-id, read-block: read-block }
                  { cert-id: cert-id }
                )
                (map-set certificates { cert-id: cert-id }
                  {
                    generator:     tx-sender,
                    meter-id:      meter-id,
                    read-block:    read-block,
                    mwh:           mwh,
                    source-type:   (get source-type gen),
                    vintage-start: vintage-start,
                    vintage-end:   vintage-end,
                    issued-at:     stacks-block-height,
                    status:        STATUS-ACTIVE,
                    owner:         tx-sender,
                    retired-by:    none,
                    retired-at:    none,
                    retire-reason: none
                  }
                )
                (add-cert-balance tx-sender mwh)
                (var-set total-mwh-issued (+ (var-get total-mwh-issued) mwh))
                ;; log the mint event as a transfer from the contract owner
                (log-transfer cert-id CONTRACT-OWNER tx-sender)
                (var-set next-cert-id (+ cert-id u1))
                (ok cert-id)
              )
            )
            ERR-NOT-FOUND
          )
        )
      ERR-METER-NOT-FOUND
    )
  )
)

;; ============================================================
;; CERTIFICATE TRANSFER
;; ============================================================

;; Transfer an active certificate to another principal
(define-public (transfer-certificate (cert-id uint) (recipient principal))
  (match (map-get? certificates { cert-id: cert-id })
    cert (begin
      (asserts! (is-eq (get owner cert) tx-sender) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status cert) STATUS-ACTIVE) ERR-CERT-NOT-ACTIVE)
      (asserts! (not (is-eq tx-sender recipient)) ERR-INVALID-AMOUNT)
      (let ((mwh (get mwh cert)))
        (try! (sub-cert-balance tx-sender mwh))
        (add-cert-balance recipient mwh)
        (map-set certificates { cert-id: cert-id }
          (merge cert { owner: recipient })
        )
        (log-transfer cert-id tx-sender recipient)
        (ok true)
      )
    )
    ERR-NOT-FOUND
  )
)

;; ============================================================
;; CERTIFICATE RETIREMENT
;; ============================================================

;; Retire a certificate to claim the underlying renewable energy attribute.
;; Retired certificates are permanently removed from circulation.
(define-public (retire-certificate (cert-id uint) (reason (string-ascii 128)))
  (match (map-get? certificates { cert-id: cert-id })
    cert (begin
      (asserts! (is-eq (get owner cert) tx-sender) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status cert) STATUS-ACTIVE) ERR-CERT-NOT-ACTIVE)
      (let ((mwh (get mwh cert)))
        (try! (sub-cert-balance tx-sender mwh))
        (var-set total-mwh-retired (+ (var-get total-mwh-retired) mwh))
        (ok (map-set certificates { cert-id: cert-id }
              (merge cert {
                status:        STATUS-RETIRED,
                retired-by:    (some tx-sender),
                retired-at:    (some stacks-block-height),
                retire-reason: (some reason)
              })
            ))
      )
    )
    ERR-NOT-FOUND
  )
)

;; ============================================================
;; READ-ONLY QUERIES
;; ============================================================

;; Get full certificate details by id
(define-read-only (get-certificate (cert-id uint))
  (map-get? certificates { cert-id: cert-id })
)

;; Get generator facility details
(define-read-only (get-generator (generator principal))
  (map-get? generators { generator-id: generator })
)

;; Get meter device details
(define-read-only (get-meter (meter-id uint))
  (map-get? meters { meter-id: meter-id })
)

;; Get a specific meter reading
(define-read-only (get-meter-reading (meter-id uint) (read-block uint))
  (map-get? meter-readings { meter-id: meter-id, read-block: read-block })
)

;; Get verifier details
(define-read-only (get-verifier (verifier principal))
  (map-get? verifiers { verifier: verifier })
)

;; Get the active MWh certificate balance for a holder
(define-read-only (get-balance (holder principal))
  (get-cert-balance holder)
)

;; Get overall registry statistics
(define-read-only (get-registry-stats)
  {
    total-certs-ever:  (- (var-get next-cert-id) u1),
    total-mwh-issued:  (var-get total-mwh-issued),
    total-mwh-retired: (var-get total-mwh-retired),
    total-mwh-active:  (- (var-get total-mwh-issued) (var-get total-mwh-retired)),
    total-meters-ever: (- (var-get next-meter-id) u1),
    current-block:     stacks-block-height
  }
)

;; Returns true if a meter reading has already been used to mint a certificate
(define-read-only (is-reading-used (meter-id uint) (read-block uint))
  (is-some (map-get? reading-cert-issued { meter-id: meter-id, read-block: read-block }))
)

;; Get the cert-id minted from a specific reading (none if not yet minted)
(define-read-only (get-cert-for-reading (meter-id uint) (read-block uint))
  (map-get? reading-cert-issued { meter-id: meter-id, read-block: read-block })
)

;; Get a specific transfer log entry for a certificate
(define-read-only (get-transfer (cert-id uint) (index uint))
  (map-get? cert-transfers { cert-id: cert-id, index: index })
)

;; Get the total number of transfers recorded for a certificate
(define-read-only (get-transfer-count (cert-id uint))
  (default-to u0 (get count (map-get? cert-transfer-count { cert-id: cert-id })))
)

;; Get the number of meters registered to a generator
(define-read-only (get-generator-meter-count (generator principal))
  (default-to u0 (get count (map-get? generator-meter-count { generator: generator })))
)

;; Get a specific meter-id by generator address and index
(define-read-only (get-generator-meter-at (generator principal) (index uint))
  (map-get? generator-meter-index { generator: generator, index: index })
)

;; Returns true if the address is a currently active approved verifier
(define-read-only (is-verifier (addr principal))
  (is-active-verifier addr)
)

;; Returns true if the address is a currently active registered generator
(define-read-only (is-generator (addr principal))
  (is-registered-generator addr)
)
