;; Plume Dispersion Index Contract
;; AERMOD-based exposure potential with meteorological inputs
;; Calculates atmospheric dispersion and community exposure risk

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-meteorological-data (err u201))
(define-constant err-invalid-coordinates (err u202))
(define-constant err-calculation-not-found (err u203))
(define-constant err-unauthorized-operator (err u204))
(define-constant err-invalid-stability-class (err u205))

;; Data Variables
(define-data-var calculation-counter uint u0)
(define-data-var wind-speed-weight uint u30)
(define-data-var temperature-weight uint u20)
(define-data-var stability-weight uint u50)
(define-data-var high-risk-threshold uint u70)

;; Data Maps
(define-map authorized-operators principal bool)

(define-map meteorological-data
  uint
  {
    timestamp: uint,
    operator: principal,
    wind-speed: uint,          ;; m/s * 100 (for decimals)
    wind-direction: uint,      ;; degrees
    temperature: uint,         ;; Celsius * 10
    pressure: uint,            ;; millibars
    humidity: uint,            ;; percentage
    stability-class: uint,     ;; 1-6 (A-F Pasquill stability)
    mixing-height: uint        ;; meters
  }
)

(define-map dispersion-calculations
  uint
  {
    met-data-id: uint,
    timestamp: uint,
    facility-latitude: int,
    facility-longitude: int,
    receptor-latitude: int,
    receptor-longitude: int,
    emission-rate: uint,
    stack-height: uint,
    plume-rise: uint,
    dispersion-coefficient: uint,
    ground-concentration: uint,
    exposure-index: uint,
    risk-level: (string-ascii 20)
  }
)

(define-map area-risk-profiles
  { latitude: int, longitude: int }
  {
    total-calculations: uint,
    high-risk-events: uint,
    average-exposure-index: uint,
    max-exposure-index: uint,
    last-update: uint
  }
)

;; Authorization Functions
(define-public (authorize-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-operators operator true))
  )
)

(define-public (revoke-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-delete authorized-operators operator))
  )
)

(define-read-only (is-authorized-operator (operator principal))
  (default-to false (map-get? authorized-operators operator))
)

;; Configuration Functions
(define-public (update-weights (wind uint) (temp uint) (stability uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (+ wind temp stability) u100) err-invalid-meteorological-data)
    (var-set wind-speed-weight wind)
    (var-set temperature-weight temp)
    (var-set stability-weight stability)
    (ok true)
  )
)

(define-public (update-risk-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set high-risk-threshold new-threshold))
  )
)

;; Core Functions
(define-public (submit-meteorological-data
  (wind-speed uint)
  (wind-direction uint)
  (temperature uint)
  (pressure uint)
  (humidity uint)
  (stability-class uint)
  (mixing-height uint)
  (timestamp uint))
  (let
    (
      (met-id (+ (var-get calculation-counter) u1))
    )
    (asserts! (is-authorized-operator tx-sender) err-unauthorized-operator)
    (asserts! (<= wind-direction u360) err-invalid-meteorological-data)
    (asserts! (<= humidity u100) err-invalid-meteorological-data)
    (asserts! (and (>= stability-class u1) (<= stability-class u6)) err-invalid-stability-class)
    
    (map-set meteorological-data met-id
      {
        timestamp: timestamp,
        operator: tx-sender,
        wind-speed: wind-speed,
        wind-direction: wind-direction,
        temperature: temperature,
        pressure: pressure,
        humidity: humidity,
        stability-class: stability-class,
        mixing-height: mixing-height
      }
    )
    
    (var-set calculation-counter met-id)
    (ok met-id)
  )
)

(define-public (calculate-dispersion
  (met-data-id uint)
  (facility-lat int)
  (facility-lon int)
  (receptor-lat int)
  (receptor-lon int)
  (emission-rate uint)
  (stack-height uint))
  (let
    (
      (met-data (unwrap! (map-get? meteorological-data met-data-id) err-calculation-not-found))
      (calc-id (+ (var-get calculation-counter) u1))
      (plume-rise-val (calculate-plume-rise emission-rate (get wind-speed met-data) (get stability-class met-data)))
      (dispersion-coeff (calculate-dispersion-coefficient (get stability-class met-data) stack-height))
      (ground-conc (calculate-ground-concentration emission-rate dispersion-coeff (get wind-speed met-data)))
      (exposure-idx (calculate-exposure-index ground-conc (get stability-class met-data) (get wind-speed met-data)))
      (risk (determine-risk-level exposure-idx))
    )
    (asserts! (is-authorized-operator tx-sender) err-unauthorized-operator)
    
    (map-set dispersion-calculations calc-id
      {
        met-data-id: met-data-id,
        timestamp: (get timestamp met-data),
        facility-latitude: facility-lat,
        facility-longitude: facility-lon,
        receptor-latitude: receptor-lat,
        receptor-longitude: receptor-lon,
        emission-rate: emission-rate,
        stack-height: stack-height,
        plume-rise: plume-rise-val,
        dispersion-coefficient: dispersion-coeff,
        ground-concentration: ground-conc,
        exposure-index: exposure-idx,
        risk-level: risk
      }
    )
    
    ;; Update area risk profile
    (update-area-risk receptor-lat receptor-lon exposure-idx (get timestamp met-data))
    
    (var-set calculation-counter calc-id)
    (ok calc-id)
  )
)

;; Calculation Helper Functions
(define-private (calculate-plume-rise (emission-rate uint) (wind-speed uint) (stability uint))
  ;; Simplified plume rise calculation
  ;; Higher emission rate and lower wind speed = higher plume rise
  (let
    (
      (base-rise (/ (* emission-rate u100) (+ wind-speed u1)))
      (stability-factor (- u7 stability))
    )
    (/ (* base-rise stability-factor) u10)
  )
)

(define-private (calculate-dispersion-coefficient (stability uint) (height uint))
  ;; Calculate dispersion based on Pasquill-Gifford stability class
  ;; Lower stability number = more unstable = higher dispersion
  (let
    (
      (stability-factor (* (- u7 stability) u20))
      (height-factor (/ height u10))
    )
    (+ stability-factor height-factor)
  )
)

(define-private (calculate-ground-concentration (emission-rate uint) (dispersion-coeff uint) (wind-speed uint))
  ;; Gaussian plume formula approximation
  ;; Concentration inversely proportional to dispersion and wind speed
  (if (is-eq dispersion-coeff u0)
    u0
    (/ (* emission-rate u1000) (* dispersion-coeff (+ wind-speed u1)))
  )
)

(define-private (calculate-exposure-index (concentration uint) (stability uint) (wind-speed uint))
  ;; Weighted exposure index calculation
  (let
    (
      (conc-component (/ (* concentration u40) u100))
      (stability-component (/ (* (- u7 stability) (var-get stability-weight)) u100))
      (wind-component (/ (* (if (< wind-speed u500) u100 u50) (var-get wind-speed-weight)) u100))
    )
    (+ (+ conc-component stability-component) wind-component)
  )
)

(define-private (determine-risk-level (exposure-index uint))
  (if (>= exposure-index (var-get high-risk-threshold))
    "HIGH"
    (if (>= exposure-index u40)
      "MEDIUM"
      "LOW"
    )
  )
)

(define-private (update-area-risk
  (latitude int)
  (longitude int)
  (exposure-index uint)
  (timestamp uint))
  (let
    (
      (area-key { latitude: latitude, longitude: longitude })
      (current-profile (default-to
        { total-calculations: u0, high-risk-events: u0, average-exposure-index: u0,
          max-exposure-index: u0, last-update: u0 }
        (map-get? area-risk-profiles area-key)
      ))
      (new-total (+ (get total-calculations current-profile) u1))
      (new-high-risk (if (>= exposure-index (var-get high-risk-threshold))
        (+ (get high-risk-events current-profile) u1)
        (get high-risk-events current-profile)
      ))
      (new-avg (/ (+ (* (get average-exposure-index current-profile) (get total-calculations current-profile)) exposure-index) new-total))
      (new-max (if (> exposure-index (get max-exposure-index current-profile))
        exposure-index
        (get max-exposure-index current-profile)
      ))
    )
    (map-set area-risk-profiles area-key
      {
        total-calculations: new-total,
        high-risk-events: new-high-risk,
        average-exposure-index: new-avg,
        max-exposure-index: new-max,
        last-update: timestamp
      }
    )
  )
)

;; Read-only Functions
(define-read-only (get-meteorological-data (met-id uint))
  (map-get? meteorological-data met-id)
)

(define-read-only (get-dispersion-calculation (calc-id uint))
  (map-get? dispersion-calculations calc-id)
)

(define-read-only (get-area-risk-profile (latitude int) (longitude int))
  (map-get? area-risk-profiles { latitude: latitude, longitude: longitude })
)

(define-read-only (get-calculation-count)
  (var-get calculation-counter)
)

(define-read-only (get-configuration)
  {
    wind-weight: (var-get wind-speed-weight),
    temp-weight: (var-get temperature-weight),
    stability-weight: (var-get stability-weight),
    risk-threshold: (var-get high-risk-threshold)
  }
)

;; Initialize contract owner as authorized operator
(map-set authorized-operators contract-owner true)

;; title: plume-dispersion-index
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

