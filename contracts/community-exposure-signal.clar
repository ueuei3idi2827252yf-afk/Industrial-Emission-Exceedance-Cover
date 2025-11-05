;; Community Exposure Signal Contract
;; Fence-line sensors and complaint reports correlation
;; Aggregates community exposure data and validates claims

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-sensor-not-authorized (err u301))
(define-constant err-invalid-reading (err u302))
(define-constant err-invalid-complaint (err u303))
(define-constant err-sensor-not-found (err u304))
(define-constant err-correlation-failed (err u305))
(define-constant err-signal-not-found (err u306))

;; Data Variables
(define-data-var sensor-reading-counter uint u0)
(define-data-var complaint-counter uint u0)
(define-data-var signal-counter uint u0)
(define-data-var correlation-threshold uint u70)
(define-data-var minimum-complaints uint u3)

;; Data Maps
(define-map authorized-sensors
  principal
  {
    sensor-id: (string-ascii 32),
    location-latitude: int,
    location-longitude: int,
    sensor-type: (string-ascii 20),
    active: bool
  }
)

(define-map fence-line-readings
  uint
  {
    timestamp: uint,
    sensor: principal,
    sensor-id: (string-ascii 32),
    pollutant-type: (string-ascii 10),
    concentration: uint,
    quality-flag: uint,
    latitude: int,
    longitude: int
  }
)

(define-map community-complaints
  uint
  {
    timestamp: uint,
    reporter: principal,
    latitude: int,
    longitude: int,
    complaint-type: (string-ascii 50),
    severity: uint,
    description-hash: (buff 32),
    verified: bool
  }
)

(define-map exposure-signals
  uint
  {
    timestamp: uint,
    area-latitude: int,
    area-longitude: int,
    sensor-readings-count: uint,
    complaints-count: uint,
    average-concentration: uint,
    average-severity: uint,
    correlation-score: uint,
    confidence-level: (string-ascii 20),
    validated: bool
  }
)

(define-map area-exposure-history
  { latitude: int, longitude: int }
  {
    total-signals: uint,
    validated-signals: uint,
    total-complaints: uint,
    average-correlation: uint,
    last-exposure-timestamp: uint
  }
)

;; Sensor Management
(define-public (register-sensor
  (sensor principal)
  (sensor-id (string-ascii 32))
  (latitude int)
  (longitude int)
  (sensor-type (string-ascii 20)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-sensors sensor
      {
        sensor-id: sensor-id,
        location-latitude: latitude,
        location-longitude: longitude,
        sensor-type: sensor-type,
        active: true
      }
    ))
  )
)

(define-public (deactivate-sensor (sensor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (let
      (
        (sensor-data (unwrap! (map-get? authorized-sensors sensor) err-sensor-not-found))
      )
      (ok (map-set authorized-sensors sensor
        (merge sensor-data { active: false })
      ))
    )
  )
)

(define-read-only (is-authorized-sensor (sensor principal))
  (match (map-get? authorized-sensors sensor)
    sensor-data (get active sensor-data)
    false
  )
)

;; Configuration
(define-public (update-correlation-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold u100) err-invalid-reading)
    (ok (var-set correlation-threshold new-threshold))
  )
)

(define-public (update-minimum-complaints (new-minimum uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set minimum-complaints new-minimum))
  )
)

;; Core Functions
(define-public (submit-sensor-reading
  (sensor-id (string-ascii 32))
  (pollutant-type (string-ascii 10))
  (concentration uint)
  (quality-flag uint)
  (timestamp uint))
  (let
    (
      (reading-id (+ (var-get sensor-reading-counter) u1))
      (sensor-data (unwrap! (map-get? authorized-sensors tx-sender) err-sensor-not-authorized))
    )
    (asserts! (get active sensor-data) err-sensor-not-authorized)
    (asserts! (> concentration u0) err-invalid-reading)
    (asserts! (<= quality-flag u100) err-invalid-reading)
    
    (map-set fence-line-readings reading-id
      {
        timestamp: timestamp,
        sensor: tx-sender,
        sensor-id: sensor-id,
        pollutant-type: pollutant-type,
        concentration: concentration,
        quality-flag: quality-flag,
        latitude: (get location-latitude sensor-data),
        longitude: (get location-longitude sensor-data)
      }
    )
    
    (var-set sensor-reading-counter reading-id)
    (ok reading-id)
  )
)

(define-public (submit-complaint
  (latitude int)
  (longitude int)
  (complaint-type (string-ascii 50))
  (severity uint)
  (description-hash (buff 32))
  (timestamp uint))
  (let
    (
      (complaint-id (+ (var-get complaint-counter) u1))
    )
    (asserts! (and (>= severity u1) (<= severity u10)) err-invalid-complaint)
    
    (map-set community-complaints complaint-id
      {
        timestamp: timestamp,
        reporter: tx-sender,
        latitude: latitude,
        longitude: longitude,
        complaint-type: complaint-type,
        severity: severity,
        description-hash: description-hash,
        verified: false
      }
    )
    
    (var-set complaint-counter complaint-id)
    (ok complaint-id)
  )
)

(define-public (generate-exposure-signal
  (area-lat int)
  (area-lon int)
  (reading-ids (list 10 uint))
  (complaint-ids (list 10 uint))
  (timestamp uint))
  (let
    (
      (signal-id (+ (var-get signal-counter) u1))
      (readings-count (len reading-ids))
      (complaints-count (len complaint-ids))
      (avg-concentration (calculate-average-concentration reading-ids))
      (avg-severity (calculate-average-severity complaint-ids))
      (correlation (calculate-correlation readings-count complaints-count avg-concentration avg-severity))
      (confidence (determine-confidence-level correlation complaints-count))
      (is-validated (>= correlation (var-get correlation-threshold)))
    )
    (asserts! (>= complaints-count (var-get minimum-complaints)) err-correlation-failed)
    
    (map-set exposure-signals signal-id
      {
        timestamp: timestamp,
        area-latitude: area-lat,
        area-longitude: area-lon,
        sensor-readings-count: readings-count,
        complaints-count: complaints-count,
        average-concentration: avg-concentration,
        average-severity: avg-severity,
        correlation-score: correlation,
        confidence-level: confidence,
        validated: is-validated
      }
    )
    
    ;; Update area history
    (update-area-history area-lat area-lon correlation is-validated complaints-count timestamp)
    
    (var-set signal-counter signal-id)
    (ok signal-id)
  )
)

;; Helper Functions
(define-private (calculate-average-concentration (reading-ids (list 10 uint)))
  (let
    (
      (sum (fold sum-concentrations reading-ids u0))
      (count (len reading-ids))
    )
    (if (is-eq count u0)
      u0
      (/ sum count)
    )
  )
)

(define-private (sum-concentrations (reading-id uint) (accumulator uint))
  (match (map-get? fence-line-readings reading-id)
    reading (+ accumulator (get concentration reading))
    accumulator
  )
)

(define-private (calculate-average-severity (complaint-ids (list 10 uint)))
  (let
    (
      (sum (fold sum-severities complaint-ids u0))
      (count (len complaint-ids))
    )
    (if (is-eq count u0)
      u0
      (/ sum count)
    )
  )
)

(define-private (sum-severities (complaint-id uint) (accumulator uint))
  (match (map-get? community-complaints complaint-id)
    complaint (+ accumulator (get severity complaint))
    accumulator
  )
)

(define-private (calculate-correlation (readings-count uint) (complaints-count uint) (avg-conc uint) (avg-sev uint))
  ;; Simplified correlation: combine readings count, complaints, concentration, and severity
  (let
    (
      (readings-weight u25)
      (complaints-weight u25)
      (concentration-weight u30)
      (severity-weight u20)
      (readings-score (if (> readings-count u0) (if (> (* readings-count u20) u100) u100 (* readings-count u20)) u0))
      (complaints-score (if (> complaints-count u0) (if (> (* complaints-count u10) u100) u100 (* complaints-count u10)) u0))
      (conc-score (if (> avg-conc u100) u100 (if (> (/ avg-conc u10) u100) u100 (/ avg-conc u10))))
      (sev-score (if (> (* avg-sev u10) u100) u100 (* avg-sev u10)))
    )
    (/ (+ (+ (* readings-score readings-weight) (* complaints-score complaints-weight))
          (+ (* conc-score concentration-weight) (* sev-score severity-weight)))
       u100)
  )
)

(define-private (determine-confidence-level (correlation uint) (complaints-count uint))
  (if (and (>= correlation u80) (>= complaints-count u5))
    "HIGH"
    (if (and (>= correlation u50) (>= complaints-count u3))
      "MEDIUM"
      "LOW"
    )
  )
)

(define-private (update-area-history
  (latitude int)
  (longitude int)
  (correlation uint)
  (validated bool)
  (complaints uint)
  (timestamp uint))
  (let
    (
      (area-key { latitude: latitude, longitude: longitude })
      (current-history (default-to
        { total-signals: u0, validated-signals: u0, total-complaints: u0,
          average-correlation: u0, last-exposure-timestamp: u0 }
        (map-get? area-exposure-history area-key)
      ))
      (new-total (+ (get total-signals current-history) u1))
      (new-validated (if validated (+ (get validated-signals current-history) u1) (get validated-signals current-history)))
      (new-complaints-total (+ (get total-complaints current-history) complaints))
      (new-avg-corr (/ (+ (* (get average-correlation current-history) (get total-signals current-history)) correlation) new-total))
    )
    (map-set area-exposure-history area-key
      {
        total-signals: new-total,
        validated-signals: new-validated,
        total-complaints: new-complaints-total,
        average-correlation: new-avg-corr,
        last-exposure-timestamp: timestamp
      }
    )
  )
)

;; Read-only Functions
(define-read-only (get-sensor-info (sensor principal))
  (map-get? authorized-sensors sensor)
)

(define-read-only (get-fence-line-reading (reading-id uint))
  (map-get? fence-line-readings reading-id)
)

(define-read-only (get-complaint (complaint-id uint))
  (map-get? community-complaints complaint-id)
)

(define-read-only (get-exposure-signal (signal-id uint))
  (map-get? exposure-signals signal-id)
)

(define-read-only (get-area-history (latitude int) (longitude int))
  (map-get? area-exposure-history { latitude: latitude, longitude: longitude })
)

(define-read-only (get-counters)
  {
    sensor-readings: (var-get sensor-reading-counter),
    complaints: (var-get complaint-counter),
    signals: (var-get signal-counter)
  }
)

(define-read-only (get-configuration)
  {
    correlation-threshold: (var-get correlation-threshold),
    minimum-complaints: (var-get minimum-complaints)
  }
)

;; title: community-exposure-signal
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

