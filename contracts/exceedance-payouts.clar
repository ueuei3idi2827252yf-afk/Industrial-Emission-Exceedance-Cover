;; Exceedance Payouts Contract
;; Manages parametric policy terms and executes automatic payouts
;; Evaluates combined thresholds from emissions, dispersion, and exposure data

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u400))
(define-constant err-policy-not-found (err u401))
(define-constant err-insufficient-funds (err u402))
(define-constant err-claim-not-found (err u403))
(define-constant err-claim-already-processed (err u404))
(define-constant err-threshold-not-met (err u405))
(define-constant err-policy-expired (err u406))
(define-constant err-policy-not-active (err u407))
(define-constant err-invalid-amount (err u408))

;; Data Variables
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var payout-counter uint u0)
(define-data-var total-pool-funds uint u0)
(define-data-var base-payout-amount uint u1000000) ;; microSTX

;; Data Maps
(define-map parametric-policies
  uint
  {
    policy-holder: principal,
    coverage-area-lat: int,
    coverage-area-lon: int,
    coverage-radius: uint,
    premium-paid: uint,
    coverage-amount: uint,
    start-block: uint,
    end-block: uint,
    active: bool,
    claims-filed: uint,
    payouts-received: uint
  }
)

(define-map exceedance-claims
  uint
  {
    policy-id: uint,
    timestamp: uint,
    claim-block: uint,
    emission-reading-id: uint,
    dispersion-calc-id: uint,
    exposure-signal-id: uint,
    emission-severity: uint,
    dispersion-risk: uint,
    exposure-correlation: uint,
    combined-score: uint,
    status: (string-ascii 20),
    processed-block: uint
  }
)

(define-map payout-records
  uint
  {
    claim-id: uint,
    policy-id: uint,
    recipient: principal,
    amount: uint,
    timestamp: uint,
    payout-block: uint,
    severity-multiplier: uint
  }
)

(define-map policy-holder-index
  principal
  (list 20 uint)
)

;; Pool Management
(define-public (deposit-to-pool (amount uint))
  (begin
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-pool-funds (+ (var-get total-pool-funds) amount))
    (ok true)
  )
)

(define-public (withdraw-from-pool (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount (var-get total-pool-funds)) err-insufficient-funds)
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (var-set total-pool-funds (- (var-get total-pool-funds) amount))
    (ok true)
  )
)

;; Policy Management
(define-public (create-policy
  (coverage-lat int)
  (coverage-lon int)
  (coverage-radius uint)
  (premium uint)
  (coverage-amount uint)
  (duration-blocks uint))
  (let
    (
      (policy-id (+ (var-get policy-counter) u1))
      (current-holder-policies (default-to (list) (map-get? policy-holder-index tx-sender)))
    )
    (asserts! (> premium u0) err-invalid-amount)
    (asserts! (> coverage-amount u0) err-invalid-amount)
    
    ;; Transfer premium
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    (var-set total-pool-funds (+ (var-get total-pool-funds) premium))
    
    ;; Create policy
    (map-set parametric-policies policy-id
      {
        policy-holder: tx-sender,
        coverage-area-lat: coverage-lat,
        coverage-area-lon: coverage-lon,
        coverage-radius: coverage-radius,
        premium-paid: premium,
        coverage-amount: coverage-amount,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        active: true,
        claims-filed: u0,
        payouts-received: u0
      }
    )
    
    ;; Update holder index
    (map-set policy-holder-index tx-sender
      (unwrap-panic (as-max-len? (append current-holder-policies policy-id) u20))
    )
    
    (var-set policy-counter policy-id)
    (ok policy-id)
  )
)

(define-public (deactivate-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? parametric-policies policy-id) err-policy-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set parametric-policies policy-id
      (merge policy { active: false })
    ))
  )
)

;; Claims Processing
(define-public (file-claim
  (policy-id uint)
  (emission-reading-id uint)
  (dispersion-calc-id uint)
  (exposure-signal-id uint)
  (emission-severity uint)
  (dispersion-risk uint)
  (exposure-correlation uint))
  (let
    (
      (policy (unwrap! (map-get? parametric-policies policy-id) err-policy-not-found))
      (claim-id (+ (var-get claim-counter) u1))
      (combined-score (calculate-combined-score emission-severity dispersion-risk exposure-correlation))
      (claim-status (if (>= combined-score u70) "APPROVED" "PENDING"))
    )
    (asserts! (get active policy) err-policy-not-active)
    (asserts! (<= stacks-block-height (get end-block policy)) err-policy-expired)
    (asserts! (is-eq tx-sender (get policy-holder policy)) err-owner-only)
    
    ;; Create claim
    (map-set exceedance-claims claim-id
      {
        policy-id: policy-id,
        timestamp: u0,
        claim-block: stacks-block-height,
        emission-reading-id: emission-reading-id,
        dispersion-calc-id: dispersion-calc-id,
        exposure-signal-id: exposure-signal-id,
        emission-severity: emission-severity,
        dispersion-risk: dispersion-risk,
        exposure-correlation: exposure-correlation,
        combined-score: combined-score,
        status: claim-status,
        processed-block: u0
      }
    )
    
    ;; Update policy claims count
    (map-set parametric-policies policy-id
      (merge policy { claims-filed: (+ (get claims-filed policy) u1) })
    )
    
    (var-set claim-counter claim-id)
    
    ;; Auto-process if approved
    (if (is-eq claim-status "APPROVED")
      (begin
        (try! (process-payout claim-id))
        (ok claim-id)
      )
      (ok claim-id)
    )
  )
)

(define-public (process-payout (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? exceedance-claims claim-id) err-claim-not-found))
      (policy (unwrap! (map-get? parametric-policies (get policy-id claim)) err-policy-not-found))
      (payout-id (+ (var-get payout-counter) u1))
      (severity-mult (calculate-severity-multiplier (get combined-score claim)))
      (calculated-payout (* (var-get base-payout-amount) severity-mult))
      (payout-amount (if (< calculated-payout (get coverage-amount policy)) calculated-payout (get coverage-amount policy)))
    )
    (asserts! (is-eq (get status claim) "APPROVED") err-threshold-not-met)
    (asserts! (is-eq (get processed-block claim) u0) err-claim-already-processed)
    (asserts! (<= payout-amount (var-get total-pool-funds)) err-insufficient-funds)
    
    ;; Execute payout
    (try! (as-contract (stx-transfer? payout-amount tx-sender (get policy-holder policy))))
    
    ;; Update pool funds
    (var-set total-pool-funds (- (var-get total-pool-funds) payout-amount))
    
    ;; Record payout
    (map-set payout-records payout-id
      {
        claim-id: claim-id,
        policy-id: (get policy-id claim),
        recipient: (get policy-holder policy),
        amount: payout-amount,
        timestamp: u0,
        payout-block: stacks-block-height,
        severity-multiplier: severity-mult
      }
    )
    
    ;; Update claim status
    (map-set exceedance-claims claim-id
      (merge claim { status: "PAID", processed-block: stacks-block-height })
    )
    
    ;; Update policy payout count
    (map-set parametric-policies (get policy-id claim)
      (merge policy { payouts-received: (+ (get payouts-received policy) u1) })
    )
    
    (var-set payout-counter payout-id)
    (ok payout-amount)
  )
)

;; Calculation Functions
(define-private (calculate-combined-score (emission uint) (dispersion uint) (exposure uint))
  ;; Weighted average: 40% emission, 30% dispersion, 30% exposure
  (/ (+ (+ (* emission u40) (* dispersion u30)) (* exposure u30)) u100)
)

(define-private (calculate-severity-multiplier (combined-score uint))
  ;; Progressive multiplier based on severity
  (if (>= combined-score u90)
    u5
    (if (>= combined-score u80)
      u4
      (if (>= combined-score u70)
        u3
        (if (>= combined-score u60)
          u2
          u1
        )
      )
    )
  )
)

;; Administrative Functions
(define-public (update-base-payout (new-amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set base-payout-amount new-amount))
  )
)

(define-public (approve-pending-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? exceedance-claims claim-id) err-claim-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status claim) "PENDING") err-claim-already-processed)
    
    (map-set exceedance-claims claim-id
      (merge claim { status: "APPROVED" })
    )
    
    (ok true)
  )
)

(define-public (reject-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? exceedance-claims claim-id) err-claim-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (is-eq (get status claim) "PAID")) err-claim-already-processed)
    
    (ok (map-set exceedance-claims claim-id
      (merge claim { status: "REJECTED", processed-block: stacks-block-height })
    ))
  )
)

;; Read-only Functions
(define-read-only (get-policy (policy-id uint))
  (map-get? parametric-policies policy-id)
)

(define-read-only (get-claim (claim-id uint))
  (map-get? exceedance-claims claim-id)
)

(define-read-only (get-payout (payout-id uint))
  (map-get? payout-records payout-id)
)

(define-read-only (get-holder-policies (holder principal))
  (map-get? policy-holder-index holder)
)

(define-read-only (get-pool-balance)
  (var-get total-pool-funds)
)

(define-read-only (get-counters)
  {
    policies: (var-get policy-counter),
    claims: (var-get claim-counter),
    payouts: (var-get payout-counter)
  }
)

(define-read-only (get-base-payout)
  (var-get base-payout-amount)
)

;; title: exceedance-payouts
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

