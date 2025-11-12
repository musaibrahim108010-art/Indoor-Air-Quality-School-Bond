;; Payment Curve Contract
;; Payout per school-day within target IAQ envelopes
;; Automates financial disbursements based on compliance performance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-authorized (err u301))
(define-constant err-invalid-school (err u302))
(define-constant err-invalid-amount (err u303))
(define-constant err-insufficient-balance (err u304))
(define-constant err-payment-exists (err u305))
(define-constant err-invalid-tier (err u306))
(define-constant err-bond-not-active (err u307))

;; Payment tiers (compliance rate thresholds)
(define-constant tier-excellent u9500) ;; 95%+ compliance
(define-constant tier-good u8500) ;; 85-94% compliance
(define-constant tier-acceptable u7500) ;; 75-84% compliance

;; Data Variables
(define-data-var next-bond-id uint u1)
(define-data-var next-payment-id uint u1)
(define-data-var treasury-balance uint u0)

;; Data Maps
(define-map bonds
  { bond-id: uint }
  {
    school-id: uint,
    bond-name: (string-ascii 100),
    total-amount: uint,
    daily-base-rate: uint,
    start-date: uint,
    end-date: uint,
    is-active: bool,
    created-at: uint,
    beneficiary: principal
  }
)

(define-map payment-tiers
  { bond-id: uint, tier-level: uint }
  {
    min-compliance: uint,
    multiplier: uint ;; * 100 (e.g., 150 = 1.5x)
  }
)

(define-map daily-payments
  { payment-id: uint }
  {
    bond-id: uint,
    date: uint,
    compliance-rate: uint,
    tier-level: uint,
    base-amount: uint,
    multiplier: uint,
    final-amount: uint,
    paid-to: principal,
    paid-at: uint
  }
)

(define-map bond-totals
  { bond-id: uint }
  {
    total-paid: uint,
    total-days: uint,
    avg-compliance: uint,
    last-payment-date: uint
  }
)

(define-map authorized-processors
  { processor: principal }
  { authorized: bool }
)

(define-map school-bonds
  { school-id: uint }
  { bond-ids: (list 10 uint) }
)

;; Read-only functions
(define-read-only (get-bond (bond-id uint))
  (map-get? bonds { bond-id: bond-id })
)

(define-read-only (get-payment (payment-id uint))
  (map-get? daily-payments { payment-id: payment-id })
)

(define-read-only (get-bond-totals (bond-id uint))
  (map-get? bond-totals { bond-id: bond-id })
)

(define-read-only (get-payment-tier (bond-id uint) (tier-level uint))
  (map-get? payment-tiers { bond-id: bond-id, tier-level: tier-level })
)

(define-read-only (is-processor-authorized (processor principal))
  (default-to false (get authorized (map-get? authorized-processors { processor: processor })))
)

(define-read-only (get-treasury-balance)
  (ok (var-get treasury-balance))
)

(define-read-only (calculate-payment
    (base-rate uint)
    (compliance-rate uint)
  )
  (let
    (
      (tier-multiplier
        (if (>= compliance-rate tier-excellent)
          u150 ;; 1.5x for excellent
          (if (>= compliance-rate tier-good)
            u125 ;; 1.25x for good
            (if (>= compliance-rate tier-acceptable)
              u100 ;; 1.0x for acceptable
              u50 ;; 0.5x for below acceptable
            )
          )
        )
      )
      (final-amount (/ (* base-rate tier-multiplier) u100))
    )
    (ok {
      tier-multiplier: tier-multiplier,
      calculated-amount: final-amount
    })
  )
)

(define-read-only (get-tier-for-compliance (compliance-rate uint))
  (ok
    (if (>= compliance-rate tier-excellent)
      u3
      (if (>= compliance-rate tier-good)
        u2
        (if (>= compliance-rate tier-acceptable)
          u1
          u0
        )
      )
    )
  )
)

(define-read-only (estimate-daily-payment
    (bond-id uint)
    (compliance-rate uint)
  )
  (match (get-bond bond-id)
    bond-data
      (let
        (
          (base-rate (get daily-base-rate bond-data))
          (calculation (unwrap-panic (calculate-payment base-rate compliance-rate)))
        )
        (ok (get calculated-amount calculation))
      )
    (err err-invalid-school)
  )
)

(define-read-only (get-school-bonds (school-id uint))
  (map-get? school-bonds { school-id: school-id })
)

(define-read-only (check-bond-status (bond-id uint) (current-date uint))
  (match (get-bond bond-id)
    bond-data
      (ok {
        is-active: (get is-active bond-data),
        is-in-period: (and
          (>= current-date (get start-date bond-data))
          (<= current-date (get end-date bond-data))
        ),
        school-id: (get school-id bond-data)
      })
    (err err-invalid-school)
  )
)

;; Public functions
(define-public (authorize-processor (processor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-processors
      { processor: processor }
      { authorized: true }
    ))
  )
)

(define-public (revoke-processor (processor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-processors
      { processor: processor }
      { authorized: false }
    ))
  )
)

(define-public (deposit-to-treasury (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    ;; In production, this would handle STX transfers
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (ok amount)
  )
)

(define-public (create-bond
    (school-id uint)
    (bond-name (string-ascii 100))
    (total-amount uint)
    (daily-base-rate uint)
    (start-date uint)
    (end-date uint)
    (beneficiary principal)
  )
  (let
    (
      (bond-id (var-get next-bond-id))
      (current-time stacks-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> end-date start-date) err-invalid-amount)
    (asserts! (> total-amount u0) err-invalid-amount)
    
    (map-set bonds
      { bond-id: bond-id }
      {
        school-id: school-id,
        bond-name: bond-name,
        total-amount: total-amount,
        daily-base-rate: daily-base-rate,
        start-date: start-date,
        end-date: end-date,
        is-active: true,
        created-at: current-time,
        beneficiary: beneficiary
      }
    )
    
    ;; Initialize payment tiers
    (map-set payment-tiers
      { bond-id: bond-id, tier-level: u3 }
      { min-compliance: tier-excellent, multiplier: u150 }
    )
    (map-set payment-tiers
      { bond-id: bond-id, tier-level: u2 }
      { min-compliance: tier-good, multiplier: u125 }
    )
    (map-set payment-tiers
      { bond-id: bond-id, tier-level: u1 }
      { min-compliance: tier-acceptable, multiplier: u100 }
    )
    
    ;; Initialize bond totals
    (map-set bond-totals
      { bond-id: bond-id }
      { total-paid: u0, total-days: u0, avg-compliance: u0, last-payment-date: u0 }
    )
    
    ;; Add to school's bond list
    (match (map-get? school-bonds { school-id: school-id })
      existing
        (map-set school-bonds
          { school-id: school-id }
          { bond-ids: (unwrap-panic (as-max-len? (append (get bond-ids existing) bond-id) u10)) }
        )
      (map-set school-bonds
        { school-id: school-id }
        { bond-ids: (list bond-id) }
      )
    )
    
    (var-set next-bond-id (+ bond-id u1))
    (ok bond-id)
  )
)

(define-public (process-daily-payment
    (bond-id uint)
    (date uint)
    (compliance-rate uint)
  )
  (let
    (
      (payment-id (var-get next-payment-id))
      (current-time stacks-block-height)
      (bond-data (unwrap! (get-bond bond-id) err-invalid-school))
      (base-rate (get daily-base-rate bond-data))
      (calculation (unwrap! (calculate-payment base-rate compliance-rate) err-invalid-amount))
      (payment-amount (get calculated-amount calculation))
      (tier-mult (get tier-multiplier calculation))
      (tier-level (unwrap! (get-tier-for-compliance compliance-rate) err-invalid-tier))
      (bond-total (default-to
        { total-paid: u0, total-days: u0, avg-compliance: u0, last-payment-date: u0 }
        (get-bond-totals bond-id)
      ))
    )
    ;; Verify bond is active
    (asserts! (get is-active bond-data) err-bond-not-active)
    
    ;; Verify processor is authorized
    (asserts! (is-processor-authorized tx-sender) err-not-authorized)
    
    ;; Verify sufficient treasury balance
    (asserts! (>= (var-get treasury-balance) payment-amount) err-insufficient-balance)
    
    ;; Record payment
    (map-set daily-payments
      { payment-id: payment-id }
      {
        bond-id: bond-id,
        date: date,
        compliance-rate: compliance-rate,
        tier-level: tier-level,
        base-amount: base-rate,
        multiplier: tier-mult,
        final-amount: payment-amount,
        paid-to: (get beneficiary bond-data),
        paid-at: current-time
      }
    )
    
    ;; Update bond totals
    (let
      (
        (new-total-paid (+ (get total-paid bond-total) payment-amount))
        (new-total-days (+ (get total-days bond-total) u1))
        (new-avg-compliance (/ (+ (* (get avg-compliance bond-total) (get total-days bond-total)) compliance-rate) new-total-days))
      )
      (map-set bond-totals
        { bond-id: bond-id }
        {
          total-paid: new-total-paid,
          total-days: new-total-days,
          avg-compliance: new-avg-compliance,
          last-payment-date: date
        }
      )
    )
    
    ;; Deduct from treasury
    (var-set treasury-balance (- (var-get treasury-balance) payment-amount))
    (var-set next-payment-id (+ payment-id u1))
    
    (ok payment-id)
  )
)

(define-public (update-daily-rate (bond-id uint) (new-rate uint))
  (let
    (
      (bond-data (unwrap! (get-bond bond-id) err-invalid-school))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (ok (map-set bonds
      { bond-id: bond-id }
      (merge bond-data { daily-base-rate: new-rate })
    ))
  )
)

(define-public (deactivate-bond (bond-id uint))
  (let
    (
      (bond-data (unwrap! (get-bond bond-id) err-invalid-school))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (ok (map-set bonds
      { bond-id: bond-id }
      (merge bond-data { is-active: false })
    ))
  )
)

(define-public (reactivate-bond (bond-id uint))
  (let
    (
      (bond-data (unwrap! (get-bond bond-id) err-invalid-school))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (ok (map-set bonds
      { bond-id: bond-id }
      (merge bond-data { is-active: true })
    ))
  )
)

;; title: payment-curve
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

