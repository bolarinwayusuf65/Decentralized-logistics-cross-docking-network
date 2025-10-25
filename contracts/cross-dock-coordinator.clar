;; Cross-Dock Coordinator Contract
;; Manages shipment routing, facility coordination, and inter-facility settlements

;; Error constants
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INVALID (err u102))
(define-constant ERR_INSUFFICIENT_FUNDS (err u103))
(define-constant ERR_CAPACITY_EXCEEDED (err u104))
(define-constant ERR_ALREADY_PROCESSED (err u105))

;; Data variables
(define-data-var facility-count uint u0)
(define-data-var shipment-count uint u0)

;; Contract admin
(define-constant contract-admin tx-sender)

;; Cross-dock facilities
(define-map facilities
  { facility-id: uint }
  {
    operator: principal,
    name: (string-ascii 100),
    location: (string-ascii 100),
    capacity: uint,
    current-load: uint,
    handling-fee: uint,
    is-active: bool,
    total-processed: uint
  }
)

;; Shipments
(define-map shipments
  { shipment-id: uint }
  {
    shipper: principal,
    origin-facility: uint,
    destination-facility: uint,
    weight: uint,
    status: (string-ascii 20),
    handling-cost: uint,
    created-at: uint,
    completed-at: (optional uint)
  }
)

;; Inter-facility settlements
(define-map settlements
  { shipment-id: uint }
  {
    amount: uint,
    from-facility: uint,
    to-facility: uint,
    paid: bool
  }
)

;; Read-only functions
(define-read-only (get-facility (facility-id uint))
  (map-get? facilities { facility-id: facility-id })
)

(define-read-only (get-shipment (shipment-id uint))
  (map-get? shipments { shipment-id: shipment-id })
)

(define-read-only (get-settlement (shipment-id uint))
  (map-get? settlements { shipment-id: shipment-id })
)

(define-read-only (get-facility-count) (ok (var-get facility-count)))
(define-read-only (get-shipment-count) (ok (var-get shipment-count)))

(define-read-only (get-facility-utilization (facility-id uint))
  (match (get-facility facility-id)
    fac (ok (/ (* (get current-load fac) u100) (get capacity fac)))
    (err ERR_NOT_FOUND)
  )
)

;; Public functions

;; Register a cross-dock facility
(define-public (register-facility
  (name (string-ascii 100))
  (location (string-ascii 100))
  (capacity uint)
  (handling-fee uint)
)
  (let ((new-id (+ (var-get facility-count) u1)))
    (asserts! (> capacity u0) ERR_INVALID)
    (map-set facilities { facility-id: new-id }
      { operator: tx-sender,
        name: name,
        location: location,
        capacity: capacity,
        current-load: u0,
        handling-fee: handling-fee,
        is-active: true,
        total-processed: u0 })
    (var-set facility-count new-id)
    (ok new-id)
  )
)

;; Create shipment through cross-dock network
(define-public (create-shipment
  (origin-facility uint)
  (destination-facility uint)
  (weight uint)
)
  (let (
        (origin (unwrap! (get-facility origin-facility) ERR_NOT_FOUND))
        (dest (unwrap! (get-facility destination-facility) ERR_NOT_FOUND))
        (new-ship-id (+ (var-get shipment-count) u1))
        (total-cost (+ (get handling-fee origin) (get handling-fee dest)))
      )
    (asserts! (> weight u0) ERR_INVALID)
    (asserts! (get is-active origin) ERR_INVALID)
    (asserts! (get is-active dest) ERR_INVALID)
    (asserts! (<= (+ (get current-load origin) weight) (get capacity origin)) ERR_CAPACITY_EXCEEDED)
    (map-set shipments { shipment-id: new-ship-id }
      { shipper: tx-sender,
        origin-facility: origin-facility,
        destination-facility: destination-facility,
        weight: weight,
        status: "created",
        handling-cost: total-cost,
        created-at: stacks-block-height,
        completed-at: none })
    (map-set settlements { shipment-id: new-ship-id }
      { amount: total-cost,
        from-facility: origin-facility,
        to-facility: destination-facility,
        paid: false })
    (map-set facilities { facility-id: origin-facility }
      (merge origin { current-load: (+ (get current-load origin) weight) }))
    (var-set shipment-count new-ship-id)
    (ok new-ship-id)
  )
)

;; Process shipment (move through facility)
(define-public (process-shipment (shipment-id uint) (new-status (string-ascii 20)))
  (let ((ship (unwrap! (get-shipment shipment-id) ERR_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get shipper ship)) ERR_UNAUTHORIZED)
    (map-set shipments { shipment-id: shipment-id }
      (merge ship { status: new-status }))
    (ok true)
  )
)

;; Complete shipment
(define-public (complete-shipment (shipment-id uint))
  (let (
        (ship (unwrap! (get-shipment shipment-id) ERR_NOT_FOUND))
        (origin (unwrap! (get-facility (get origin-facility ship)) ERR_NOT_FOUND))
        (dest (unwrap! (get-facility (get destination-facility ship)) ERR_NOT_FOUND))
      )
    (asserts! (is-eq tx-sender (get shipper ship)) ERR_UNAUTHORIZED)
    (map-set shipments { shipment-id: shipment-id }
      (merge ship { status: "completed", completed-at: (some stacks-block-height) }))
    (map-set facilities { facility-id: (get origin-facility ship) }
      (merge origin { 
        current-load: (- (get current-load origin) (get weight ship)),
        total-processed: (+ (get total-processed origin) u1)
      }))
    (map-set facilities { facility-id: (get destination-facility ship) }
      (merge dest { total-processed: (+ (get total-processed dest) u1) }))
    (ok true)
  )
)

;; Settle payment between facilities
(define-public (settle-payment (shipment-id uint))
  (let (
        (settle (unwrap! (get-settlement shipment-id) ERR_NOT_FOUND))
        (ship (unwrap! (get-shipment shipment-id) ERR_NOT_FOUND))
        (origin-fac (unwrap! (get-facility (get from-facility settle)) ERR_NOT_FOUND))
        (dest-fac (unwrap! (get-facility (get to-facility settle)) ERR_NOT_FOUND))
      )
    (asserts! (is-eq tx-sender (get shipper ship)) ERR_UNAUTHORIZED)
    (asserts! (not (get paid settle)) ERR_ALREADY_PROCESSED)
    (unwrap! (stx-transfer? (get amount settle) tx-sender (get operator origin-fac)) ERR_INSUFFICIENT_FUNDS)
    (unwrap! (stx-transfer? (get handling-fee dest-fac) tx-sender (get operator dest-fac)) ERR_INSUFFICIENT_FUNDS)
    (map-set settlements { shipment-id: shipment-id }
      (merge settle { paid: true }))
    (ok true)
  )
)

;; Update facility capacity
(define-public (update-facility-capacity (facility-id uint) (new-capacity uint))
  (let ((fac (unwrap! (get-facility facility-id) ERR_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get operator fac)) ERR_UNAUTHORIZED)
    (asserts! (> new-capacity u0) ERR_INVALID)
    (map-set facilities { facility-id: facility-id }
      (merge fac { capacity: new-capacity }))
    (ok true)
  )
)

;; Toggle facility status
(define-public (toggle-facility (facility-id uint) (active bool))
  (let ((fac (unwrap! (get-facility facility-id) ERR_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get operator fac)) ERR_UNAUTHORIZED)
    (map-set facilities { facility-id: facility-id }
      (merge fac { is-active: active }))
    (ok true)
  )
)

;; title: cross-dock-coordinator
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

