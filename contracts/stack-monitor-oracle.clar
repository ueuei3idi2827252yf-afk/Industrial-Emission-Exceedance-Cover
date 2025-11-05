;; Stack Monitor Oracle Contract
;; Continuous Emissions Monitoring System (CEMS) for NOx, SO2, VOCs
;; Ingests and validates industrial stack emissions data

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-data (err u101))
(define-constant err-data-source-not-authorized (err u102))
(define-constant err-reading-not-found (err u103))
(define-constant err-timestamp-invalid (err u104))
(define-constant err-concentration-invalid (err u105))

;; Data Variables
(define-data-var reading-counter uint u0)
(define-data-var nox-threshold uint u400) ;; ppb
(define-data-var so2-threshold uint u750) ;; ppb
(define-data-var voc-threshold uint u200) ;; ppb

;; Data Maps
(define-map authorized-sources principal bool)

(define-map emission-readings
  uint
  {
    timestamp: uint,
    source: principal,
    facility-id: (string-ascii 64),
    nox-concentration: uint,
    so2-concentration: uint,
    voc-concentration: uint,
    temperature: uint,
    pressure: uint,
    flow-rate: uint,
    validated: bool
  }
)

(define-map facility-statistics
  (string-ascii 64)
  {
    total-readings: uint,
    exceedances: uint,
    last-reading-timestamp: uint,
    average-nox: uint,
    average-so2: uint,
    average-voc: uint
  }
)

(define-map exceedance-events
  uint
  {
    reading-id: uint,
    timestamp: uint,
    facility-id: (string-ascii 64),
    pollutant-type: (string-ascii 10),
    concentration: uint,
    threshold: uint,
    severity-factor: uint
  }
)

(define-data-var exceedance-counter uint u0)

;; Authorization Functions
(define-public (authorize-source (source principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-sources source true))
  )
)

(define-public (revoke-source (source principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-delete authorized-sources source))
  )
)

(define-read-only (is-authorized-source (source principal))
  (default-to false (map-get? authorized-sources source))
)

;; Threshold Management
(define-public (update-nox-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set nox-threshold new-threshold))
  )
)

(define-public (update-so2-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set so2-threshold new-threshold))
  )
)

(define-public (update-voc-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set voc-threshold new-threshold))
  )
)

;; Core Functions
(define-public (submit-emission-reading
  (facility-id (string-ascii 64))
  (nox uint)
  (so2 uint)
  (voc uint)
  (temperature uint)
  (pressure uint)
  (flow-rate uint)
  (timestamp uint))
  (let
    (
      (reading-id (+ (var-get reading-counter) u1))
    )
    (asserts! (is-authorized-source tx-sender) err-data-source-not-authorized)
    (asserts! (> timestamp u0) err-timestamp-invalid)
    (asserts! (and (>= nox u0) (>= so2 u0) (>= voc u0)) err-concentration-invalid)
    
    ;; Store the reading
    (map-set emission-readings reading-id
      {
        timestamp: timestamp,
        source: tx-sender,
        facility-id: facility-id,
        nox-concentration: nox,
        so2-concentration: so2,
        voc-concentration: voc,
        temperature: temperature,
        pressure: pressure,
        flow-rate: flow-rate,
        validated: true
      }
    )
    
    ;; Update counter
    (var-set reading-counter reading-id)
    
    ;; Update facility statistics
    (update-facility-stats facility-id nox so2 voc timestamp)
    
    ;; Check for exceedances
    (check-exceedances reading-id facility-id nox so2 voc timestamp)
    
    (ok reading-id)
  )
)

(define-private (update-facility-stats
  (facility-id (string-ascii 64))
  (nox uint)
  (so2 uint)
  (voc uint)
  (timestamp uint))
  (let
    (
      (current-stats (default-to
        { total-readings: u0, exceedances: u0, last-reading-timestamp: u0,
          average-nox: u0, average-so2: u0, average-voc: u0 }
        (map-get? facility-statistics facility-id)
      ))
      (new-total (+ (get total-readings current-stats) u1))
      (new-avg-nox (/ (+ (* (get average-nox current-stats) (get total-readings current-stats)) nox) new-total))
      (new-avg-so2 (/ (+ (* (get average-so2 current-stats) (get total-readings current-stats)) so2) new-total))
      (new-avg-voc (/ (+ (* (get average-voc current-stats) (get total-readings current-stats)) voc) new-total))
    )
    (map-set facility-statistics facility-id
      {
        total-readings: new-total,
        exceedances: (get exceedances current-stats),
        last-reading-timestamp: timestamp,
        average-nox: new-avg-nox,
        average-so2: new-avg-so2,
        average-voc: new-avg-voc
      }
    )
  )
)

(define-private (check-exceedances
  (reading-id uint)
  (facility-id (string-ascii 64))
  (nox uint)
  (so2 uint)
  (voc uint)
  (timestamp uint))
  (begin
    (if (> nox (var-get nox-threshold))
      (record-exceedance reading-id facility-id "NOx" nox (var-get nox-threshold) timestamp)
      true
    )
    (if (> so2 (var-get so2-threshold))
      (record-exceedance reading-id facility-id "SO2" so2 (var-get so2-threshold) timestamp)
      true
    )
    (if (> voc (var-get voc-threshold))
      (record-exceedance reading-id facility-id "VOC" voc (var-get voc-threshold) timestamp)
      true
    )
  )
)

(define-private (record-exceedance
  (reading-id uint)
  (facility-id (string-ascii 64))
  (pollutant-type (string-ascii 10))
  (concentration uint)
  (threshold uint)
  (timestamp uint))
  (let
    (
      (exceedance-id (+ (var-get exceedance-counter) u1))
      (severity (calculate-severity concentration threshold))
    )
    (map-set exceedance-events exceedance-id
      {
        reading-id: reading-id,
        timestamp: timestamp,
        facility-id: facility-id,
        pollutant-type: pollutant-type,
        concentration: concentration,
        threshold: threshold,
        severity-factor: severity
      }
    )
    (var-set exceedance-counter exceedance-id)
    
    ;; Update facility exceedance count
    (let
      (
        (current-stats (unwrap-panic (map-get? facility-statistics facility-id)))
      )
      (map-set facility-statistics facility-id
        (merge current-stats { exceedances: (+ (get exceedances current-stats) u1) })
      )
    )
  )
)

(define-private (calculate-severity (concentration uint) (threshold uint))
  (/ (* (- concentration threshold) u100) threshold)
)

;; Read-only Functions
(define-read-only (get-emission-reading (reading-id uint))
  (map-get? emission-readings reading-id)
)

(define-read-only (get-facility-stats (facility-id (string-ascii 64)))
  (map-get? facility-statistics facility-id)
)

(define-read-only (get-exceedance-event (exceedance-id uint))
  (map-get? exceedance-events exceedance-id)
)

(define-read-only (get-reading-count)
  (var-get reading-counter)
)

(define-read-only (get-exceedance-count)
  (var-get exceedance-counter)
)

(define-read-only (get-thresholds)
  {
    nox: (var-get nox-threshold),
    so2: (var-get so2-threshold),
    voc: (var-get voc-threshold)
  }
)

;; Initialize contract owner as authorized source
(map-set authorized-sources contract-owner true)

;; title: stack-monitor-oracle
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

