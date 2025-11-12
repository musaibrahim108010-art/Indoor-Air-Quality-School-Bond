;; IAQ Oracle Contract
;; Streams continuous environmental data from certified sensors
;; Includes CO2, PM2.5, VOCs, temperature, RH with calibration attestations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-sensor (err u101))
(define-constant err-invalid-reading (err u102))
(define-constant err-not-authorized (err u103))
(define-constant err-sensor-exists (err u104))
(define-constant err-calibration-expired (err u105))

;; Data Variables
(define-data-var next-sensor-id uint u1)
(define-data-var next-reading-id uint u1)

;; Data Maps
(define-map sensors
  { sensor-id: uint }
  {
    school-id: (string-ascii 50),
    location: (string-ascii 100),
    operator: principal,
    calibration-date: uint,
    calibration-expiry: uint,
    is-active: bool,
    created-at: uint
  }
)

(define-map sensor-readings
  { reading-id: uint }
  {
    sensor-id: uint,
    timestamp: uint,
    co2-ppm: uint,
    pm25-ugm3: uint,
    voc-ppb: uint,
    temperature-c: int,
    humidity-percent: uint,
    attestation-hash: (buff 32)
  }
)

(define-map authorized-operators
  { operator: principal }
  { authorized: bool }
)

(define-map school-sensors
  { school-id: (string-ascii 50) }
  { sensor-ids: (list 20 uint) }
)

;; Read-only functions
(define-read-only (get-sensor (sensor-id uint))
  (map-get? sensors { sensor-id: sensor-id })
)

(define-read-only (get-reading (reading-id uint))
  (map-get? sensor-readings { reading-id: reading-id })
)

(define-read-only (is-operator-authorized (operator principal))
  (default-to false (get authorized (map-get? authorized-operators { operator: operator })))
)

(define-read-only (get-sensor-status (sensor-id uint))
  (match (map-get? sensors { sensor-id: sensor-id })
    sensor-data
      (let
        (
          (current-time stacks-block-height)
          (is-calibrated (> (get calibration-expiry sensor-data) current-time))
        )
        (ok {
          is-active: (get is-active sensor-data),
          is-calibrated: is-calibrated,
          school-id: (get school-id sensor-data),
          operator: (get operator sensor-data)
        })
      )
    (err err-invalid-sensor)
  )
)

(define-read-only (get-latest-reading-for-sensor (sensor-id uint))
  (let
    (
      (current-reading-id (- (var-get next-reading-id) u1))
    )
    (get-reading current-reading-id)
  )
)

(define-read-only (check-iaq-compliance (co2 uint) (pm25 uint) (voc uint) (temp int) (humidity uint))
  (let
    (
      (co2-ok (<= co2 u1000))
      (pm25-ok (<= pm25 u12))
      (voc-ok (<= voc u500))
      (temp-ok (and (>= temp 20) (<= temp 23)))
      (humidity-ok (and (>= humidity u30) (<= humidity u60)))
    )
    (ok {
      compliant: (and co2-ok (and pm25-ok (and voc-ok (and temp-ok humidity-ok)))),
      co2-compliant: co2-ok,
      pm25-compliant: pm25-ok,
      voc-compliant: voc-ok,
      temp-compliant: temp-ok,
      humidity-compliant: humidity-ok
    })
  )
)

(define-read-only (get-school-sensors (school-id (string-ascii 50)))
  (map-get? school-sensors { school-id: school-id })
)

;; Public functions
(define-public (authorize-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-operators
      { operator: operator }
      { authorized: true }
    ))
  )
)

(define-public (revoke-operator (operator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-operators
      { operator: operator }
      { authorized: false }
    ))
  )
)

(define-public (register-sensor
    (school-id (string-ascii 50))
    (location (string-ascii 100))
    (calibration-date uint)
    (calibration-duration uint)
  )
  (let
    (
      (sensor-id (var-get next-sensor-id))
      (current-time stacks-block-height)
    )
    (asserts! (is-operator-authorized tx-sender) err-not-authorized)
    (asserts! (is-none (get-sensor sensor-id)) err-sensor-exists)
    
    (map-set sensors
      { sensor-id: sensor-id }
      {
        school-id: school-id,
        location: location,
        operator: tx-sender,
        calibration-date: calibration-date,
        calibration-expiry: (+ calibration-date calibration-duration),
        is-active: true,
        created-at: current-time
      }
    )
    
    ;; Add sensor to school's sensor list
    (match (map-get? school-sensors { school-id: school-id })
      existing
        (map-set school-sensors
          { school-id: school-id }
          { sensor-ids: (unwrap-panic (as-max-len? (append (get sensor-ids existing) sensor-id) u20)) }
        )
      (map-set school-sensors
        { school-id: school-id }
        { sensor-ids: (list sensor-id) }
      )
    )
    
    (var-set next-sensor-id (+ sensor-id u1))
    (ok sensor-id)
  )
)

(define-public (submit-reading
    (sensor-id uint)
    (co2-ppm uint)
    (pm25-ugm3 uint)
    (voc-ppb uint)
    (temperature-c int)
    (humidity-percent uint)
    (attestation-hash (buff 32))
  )
  (let
    (
      (reading-id (var-get next-reading-id))
      (current-time stacks-block-height)
      (sensor-data (unwrap! (get-sensor sensor-id) err-invalid-sensor))
    )
    ;; Verify sensor exists and is active
    (asserts! (get is-active sensor-data) err-invalid-sensor)
    
    ;; Verify operator is authorized
    (asserts! (is-eq tx-sender (get operator sensor-data)) err-not-authorized)
    
    ;; Verify calibration is valid
    (asserts! (> (get calibration-expiry sensor-data) current-time) err-calibration-expired)
    
    ;; Store reading
    (map-set sensor-readings
      { reading-id: reading-id }
      {
        sensor-id: sensor-id,
        timestamp: current-time,
        co2-ppm: co2-ppm,
        pm25-ugm3: pm25-ugm3,
        voc-ppb: voc-ppb,
        temperature-c: temperature-c,
        humidity-percent: humidity-percent,
        attestation-hash: attestation-hash
      }
    )
    
    (var-set next-reading-id (+ reading-id u1))
    (ok reading-id)
  )
)

(define-public (update-calibration (sensor-id uint) (new-calibration-date uint) (duration uint))
  (let
    (
      (sensor-data (unwrap! (get-sensor sensor-id) err-invalid-sensor))
    )
    (asserts! (is-eq tx-sender (get operator sensor-data)) err-not-authorized)
    
    (ok (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data {
        calibration-date: new-calibration-date,
        calibration-expiry: (+ new-calibration-date duration)
      })
    ))
  )
)

(define-public (deactivate-sensor (sensor-id uint))
  (let
    (
      (sensor-data (unwrap! (get-sensor sensor-id) err-invalid-sensor))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get operator sensor-data))) err-not-authorized)
    
    (ok (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data { is-active: false })
    ))
  )
)

(define-public (reactivate-sensor (sensor-id uint))
  (let
    (
      (sensor-data (unwrap! (get-sensor sensor-id) err-invalid-sensor))
    )
    (asserts! (is-eq tx-sender (get operator sensor-data)) err-not-authorized)
    
    (ok (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data { is-active: true })
    ))
  )
)

;; title: iaq-oracle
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

