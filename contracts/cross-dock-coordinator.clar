;; Cross-Dock Coordinator Smart Contract
;; Manages shipments, routes, facility utilization, and inter-facility payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-invalid-capacity (err u106))
(define-constant err-facility-full (err u107))

;; Shipment status constants
(define-constant status-pending u0)
(define-constant status-in-transit u1)
(define-constant status-at-facility u2)
(define-constant status-completed u3)
(define-constant status-cancelled u4)

;; Data Variables
(define-data-var shipment-counter uint u0)
(define-data-var facility-counter uint u0)
(define-data-var total-fees-collected uint u0)

;; Data Maps
(define-map shipments
    uint
    {
        origin: principal,
        destination: principal,
        current-facility: (optional uint),
        status: uint,
        weight: uint,
        created-at: uint,
        completed-at: (optional uint),
        fee: uint
    }
)

(define-map facilities
    uint
    {
        operator: principal,
        name: (string-ascii 50),
        max-capacity: uint,
        current-utilization: uint,
        total-handled: uint,
        fee-per-unit: uint,
        earnings: uint,
        location: (string-ascii 100),
        active: bool
    }
)

(define-map facility-shipments
    {facility-id: uint, shipment-id: uint}
    {
        arrival-time: uint,
        departure-time: (optional uint),
        handling-fee: uint
    }
)

(define-map operator-facilities
    principal
    (list 100 uint)
)

(define-map shipper-shipments
    principal
    (list 100 uint)
)

;; Private Functions
(define-private (calculate-fee (weight uint) (fee-per-unit uint))
    (* weight fee-per-unit)
)

(define-private (is-facility-operator (facility-id uint) (operator principal))
    (match (map-get? facilities facility-id)
        facility (is-eq (get operator facility) operator)
        false
    )
)

;; Public Functions

;; Register a new cross-dock facility
(define-public (register-facility (name (string-ascii 50)) (max-capacity uint) (fee-per-unit uint) (location (string-ascii 100)))
    (let
        (
            (facility-id (+ (var-get facility-counter) u1))
        )
        (asserts! (> max-capacity u0) err-invalid-capacity)
        (map-set facilities facility-id
            {
                operator: tx-sender,
                name: name,
                max-capacity: max-capacity,
                current-utilization: u0,
                total-handled: u0,
                fee-per-unit: fee-per-unit,
                earnings: u0,
                location: location,
                active: true
            }
        )
        (var-set facility-counter facility-id)
        (map-set operator-facilities tx-sender
            (unwrap! (as-max-len? (append (default-to (list) (map-get? operator-facilities tx-sender)) facility-id) u100) err-already-exists)
        )
        (ok facility-id)
    )
)

;; Register a new shipment
(define-public (register-shipment (destination principal) (weight uint))
    (let
        (
            (shipment-id (+ (var-get shipment-counter) u1))
        )
        (asserts! (> weight u0) err-invalid-capacity)
        (map-set shipments shipment-id
            {
                origin: tx-sender,
                destination: destination,
                current-facility: none,
                status: status-pending,
                weight: weight,
                created-at: stacks-block-height,
                completed-at: none,
                fee: u0
            }
        )
        (var-set shipment-counter shipment-id)
        (map-set shipper-shipments tx-sender
            (unwrap! (as-max-len? (append (default-to (list) (map-get? shipper-shipments tx-sender)) shipment-id) u100) err-already-exists)
        )
        (ok shipment-id)
    )
)

;; Assign shipment to cross-dock facility
(define-public (assign-to-facility (shipment-id uint) (facility-id uint))
    (let
        (
            (shipment (unwrap! (map-get? shipments shipment-id) err-not-found))
            (facility (unwrap! (map-get? facilities facility-id) err-not-found))
            (handling-fee (calculate-fee (get weight shipment) (get fee-per-unit facility)))
        )
        (asserts! (is-eq (get origin shipment) tx-sender) err-unauthorized)
        (asserts! (is-eq (get status shipment) status-pending) err-invalid-status)
        (asserts! (get active facility) err-invalid-status)
        (asserts! (< (get current-utilization facility) (get max-capacity facility)) err-facility-full)
        
        ;; Update shipment
        (map-set shipments shipment-id
            (merge shipment {
                current-facility: (some facility-id),
                status: status-in-transit,
                fee: handling-fee
            })
        )
        
        ;; Update facility utilization
        (map-set facilities facility-id
            (merge facility {
                current-utilization: (+ (get current-utilization facility) (get weight shipment))
            })
        )
        
        ;; Record facility-shipment relationship
        (map-set facility-shipments
            {facility-id: facility-id, shipment-id: shipment-id}
            {
                arrival-time: stacks-block-height,
                departure-time: none,
                handling-fee: handling-fee
            }
        )
        
        (ok true)
    )
)

;; Mark shipment as arrived at facility
(define-public (arrive-at-facility (shipment-id uint) (facility-id uint))
    (let
        (
            (shipment (unwrap! (map-get? shipments shipment-id) err-not-found))
            (facility (unwrap! (map-get? facilities facility-id) err-not-found))
        )
        (asserts! (is-facility-operator facility-id tx-sender) err-unauthorized)
        (asserts! (is-eq (get status shipment) status-in-transit) err-invalid-status)
        (asserts! (is-eq (get current-facility shipment) (some facility-id)) err-invalid-status)
        
        (map-set shipments shipment-id
            (merge shipment {status: status-at-facility})
        )
        
        (ok true)
    )
)

;; Process shipment departure from facility
(define-public (depart-from-facility (shipment-id uint) (facility-id uint))
    (let
        (
            (shipment (unwrap! (map-get? shipments shipment-id) err-not-found))
            (facility (unwrap! (map-get? facilities facility-id) err-not-found))
            (facility-shipment (unwrap! (map-get? facility-shipments {facility-id: facility-id, shipment-id: shipment-id}) err-not-found))
        )
        (asserts! (is-facility-operator facility-id tx-sender) err-unauthorized)
        (asserts! (is-eq (get status shipment) status-at-facility) err-invalid-status)
        
        ;; Update facility-shipment record
        (map-set facility-shipments
            {facility-id: facility-id, shipment-id: shipment-id}
            (merge facility-shipment {departure-time: (some stacks-block-height)})
        )
        
        ;; Update facility stats
        (map-set facilities facility-id
            (merge facility {
                current-utilization: (- (get current-utilization facility) (get weight shipment)),
                total-handled: (+ (get total-handled facility) u1),
                earnings: (+ (get earnings facility) (get handling-fee facility-shipment))
            })
        )
        
        ;; Update shipment status
        (map-set shipments shipment-id
            (merge shipment {
                status: status-completed,
                completed-at: (some stacks-block-height),
                current-facility: none
            })
        )
        
        (var-set total-fees-collected (+ (var-get total-fees-collected) (get handling-fee facility-shipment)))
        
        (ok true)
    )
)

;; Update facility fee structure
(define-public (update-facility-fee (facility-id uint) (new-fee-per-unit uint))
    (let
        (
            (facility (unwrap! (map-get? facilities facility-id) err-not-found))
        )
        (asserts! (is-facility-operator facility-id tx-sender) err-unauthorized)
        
        (map-set facilities facility-id
            (merge facility {fee-per-unit: new-fee-per-unit})
        )
        
        (ok true)
    )
)

;; Toggle facility active status
(define-public (toggle-facility-status (facility-id uint))
    (let
        (
            (facility (unwrap! (map-get? facilities facility-id) err-not-found))
        )
        (asserts! (is-facility-operator facility-id tx-sender) err-unauthorized)
        
        (map-set facilities facility-id
            (merge facility {active: (not (get active facility))})
        )
        
        (ok true)
    )
)

;; Cancel shipment
(define-public (cancel-shipment (shipment-id uint))
    (let
        (
            (shipment (unwrap! (map-get? shipments shipment-id) err-not-found))
        )
        (asserts! (is-eq (get origin shipment) tx-sender) err-unauthorized)
        (asserts! (or (is-eq (get status shipment) status-pending) (is-eq (get status shipment) status-in-transit)) err-invalid-status)
        
        (map-set shipments shipment-id
            (merge shipment {status: status-cancelled})
        )
        
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-shipment (shipment-id uint))
    (ok (map-get? shipments shipment-id))
)

(define-read-only (get-facility (facility-id uint))
    (ok (map-get? facilities facility-id))
)

(define-read-only (get-facility-shipment (facility-id uint) (shipment-id uint))
    (ok (map-get? facility-shipments {facility-id: facility-id, shipment-id: shipment-id}))
)

(define-read-only (get-operator-facilities (operator principal))
    (ok (map-get? operator-facilities operator))
)

(define-read-only (get-shipper-shipments (shipper principal))
    (ok (map-get? shipper-shipments shipper))
)

(define-read-only (get-total-shipments)
    (ok (var-get shipment-counter))
)

(define-read-only (get-total-facilities)
    (ok (var-get facility-counter))
)

(define-read-only (get-total-fees-collected)
    (ok (var-get total-fees-collected))
)

(define-read-only (get-facility-utilization-rate (facility-id uint))
    (match (map-get? facilities facility-id)
        facility
            (if (> (get max-capacity facility) u0)
                (ok (/ (* (get current-utilization facility) u100) (get max-capacity facility)))
                (ok u0)
            )
        err-not-found
    )
)

