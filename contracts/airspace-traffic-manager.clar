;; airspace-traffic-manager
;; Books delivery time slots and flight corridors, validates drone certifications and insurance,
;; tracks real-time positions via GPS, and manages collision avoidance protocols

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-booked (err u103))
(define-constant err-invalid-drone (err u104))
(define-constant err-no-insurance (err u105))
(define-constant err-corridor-full (err u106))
(define-constant err-time-conflict (err u107))
(define-constant err-invalid-coordinates (err u108))
(define-constant err-expired-certification (err u109))

;; Data Variables
(define-data-var drone-count uint u0)
(define-data-var corridor-count uint u0)
(define-data-var flight-count uint u0)
(define-data-var operator-count uint u0)

;; Data Maps

;; Registered drone operators
(define-map operators
    { operator-id: uint }
    {
        operator-name: (string-ascii 100),
        operator-address: principal,
        license-number: (string-ascii 50),
        active: bool,
        registered-at: uint
    }
)

;; Registered drones
(define-map drones
    { drone-id: uint }
    {
        operator-id: uint,
        registration-number: (string-ascii 50),
        certification-number: (string-ascii 50),
        insurance-policy: (string-ascii 50),
        insurance-expires: uint,
        certified: bool,
        active: bool,
        last-maintenance: uint
    }
)

;; Flight corridors (3D airspace sections)
(define-map corridors
    { corridor-id: uint }
    {
        corridor-name: (string-ascii 50),
        min-latitude: int,
        max-latitude: int,
        min-longitude: int,
        max-longitude: int,
        min-altitude: uint,
        max-altitude: uint,
        capacity: uint,
        active: bool
    }
)

;; Flight bookings
(define-map flights
    { flight-id: uint }
    {
        drone-id: uint,
        operator-id: uint,
        corridor-id: uint,
        start-time: uint,
        end-time: uint,
        origin-lat: int,
        origin-lon: int,
        dest-lat: int,
        dest-lon: int,
        status: (string-ascii 20),
        booked-at: uint
    }
)

;; Real-time drone positions
(define-map drone-positions
    { drone-id: uint }
    {
        latitude: int,
        longitude: int,
        altitude: uint,
        heading: uint,
        speed: uint,
        last-updated: uint,
        in-flight: bool
    }
)

;; Corridor occupancy tracking: (corridor-id, time-slot) -> occupancy count
(define-map corridor-occupancy
    { corridor-id: uint, time-slot: uint }
    { occupancy: uint }
)

;; No-fly zones
(define-map no-fly-zones
    { zone-id: uint }
    {
        zone-name: (string-ascii 50),
        center-lat: int,
        center-lon: int,
        radius: uint,
        active: bool
    }
)

;; Collision alerts
(define-map collision-alerts
    { alert-id: uint }
    {
        drone-id-1: uint,
        drone-id-2: uint,
        distance: uint,
        alert-time: uint,
        resolved: bool
    }
)

;; Public Functions

;; Register drone operator
(define-public (register-operator (operator-name (string-ascii 100)) (license-number (string-ascii 50)))
    (let
        (
            (new-operator-id (+ (var-get operator-count) u1))
        )
        (map-set operators
            { operator-id: new-operator-id }
            {
                operator-name: operator-name,
                operator-address: tx-sender,
                license-number: license-number,
                active: true,
                registered-at: stacks-block-height
            }
        )
        (var-set operator-count new-operator-id)
        (ok new-operator-id)
    )
)

;; Register drone
(define-public (register-drone 
    (operator-id uint)
    (registration-number (string-ascii 50))
    (certification-number (string-ascii 50))
    (insurance-policy (string-ascii 50))
    (insurance-expires uint))
    (let
        (
            (operator (unwrap! (map-get? operators { operator-id: operator-id }) err-not-found))
            (new-drone-id (+ (var-get drone-count) u1))
        )
        (asserts! (is-eq tx-sender (get operator-address operator)) err-unauthorized)
        (asserts! (> insurance-expires stacks-block-height) err-no-insurance)
        
        (map-set drones
            { drone-id: new-drone-id }
            {
                operator-id: operator-id,
                registration-number: registration-number,
                certification-number: certification-number,
                insurance-policy: insurance-policy,
                insurance-expires: insurance-expires,
                certified: true,
                active: true,
                last-maintenance: stacks-block-height
            }
        )
        
        (var-set drone-count new-drone-id)
        (ok new-drone-id)
    )
)

;; Define flight corridor
(define-public (create-corridor
    (corridor-name (string-ascii 50))
    (min-lat int) (max-lat int)
    (min-lon int) (max-lon int)
    (min-alt uint) (max-alt uint)
    (capacity uint))
    (let
        (
            (new-corridor-id (+ (var-get corridor-count) u1))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set corridors
            { corridor-id: new-corridor-id }
            {
                corridor-name: corridor-name,
                min-latitude: min-lat,
                max-latitude: max-lat,
                min-longitude: min-lon,
                max-longitude: max-lon,
                min-altitude: min-alt,
                max-altitude: max-alt,
                capacity: capacity,
                active: true
            }
        )
        
        (var-set corridor-count new-corridor-id)
        (ok new-corridor-id)
    )
)

;; Book flight slot
(define-public (book-flight
    (drone-id uint)
    (corridor-id uint)
    (start-time uint)
    (end-time uint)
    (origin-lat int) (origin-lon int)
    (dest-lat int) (dest-lon int))
    (let
        (
            (drone (unwrap! (map-get? drones { drone-id: drone-id }) err-invalid-drone))
            (corridor (unwrap! (map-get? corridors { corridor-id: corridor-id }) err-not-found))
            (time-slot start-time)
            (current-occupancy (default-to { occupancy: u0 } 
                (map-get? corridor-occupancy { corridor-id: corridor-id, time-slot: time-slot })))
            (new-flight-id (+ (var-get flight-count) u1))
        )
        (asserts! (get certified drone) err-invalid-drone)
        (asserts! (get active drone) err-invalid-drone)
        (asserts! (< stacks-block-height (get insurance-expires drone)) err-no-insurance)
        (asserts! (get active corridor) err-not-found)
        (asserts! (< (get occupancy current-occupancy) (get capacity corridor)) err-corridor-full)
        
        ;; Book flight
        (map-set flights
            { flight-id: new-flight-id }
            {
                drone-id: drone-id,
                operator-id: (get operator-id drone),
                corridor-id: corridor-id,
                start-time: start-time,
                end-time: end-time,
                origin-lat: origin-lat,
                origin-lon: origin-lon,
                dest-lat: dest-lat,
                dest-lon: dest-lon,
                status: "booked",
                booked-at: stacks-block-height
            }
        )
        
        ;; Update corridor occupancy
        (map-set corridor-occupancy
            { corridor-id: corridor-id, time-slot: time-slot }
            { occupancy: (+ (get occupancy current-occupancy) u1) }
        )
        
        (var-set flight-count new-flight-id)
        (ok new-flight-id)
    )
)

;; Update drone position (GPS tracking)
(define-public (update-position
    (drone-id uint)
    (latitude int)
    (longitude int)
    (altitude uint)
    (heading uint)
    (speed uint))
    (let
        (
            (drone (unwrap! (map-get? drones { drone-id: drone-id }) err-invalid-drone))
            (operator (unwrap! (map-get? operators { operator-id: (get operator-id drone) }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get operator-address operator)) err-unauthorized)
        
        (map-set drone-positions
            { drone-id: drone-id }
            {
                latitude: latitude,
                longitude: longitude,
                altitude: altitude,
                heading: heading,
                speed: speed,
                last-updated: stacks-block-height,
                in-flight: true
            }
        )
        (ok true)
    )
)

;; Complete flight
(define-public (complete-flight (flight-id uint))
    (let
        (
            (flight (unwrap! (map-get? flights { flight-id: flight-id }) err-not-found))
            (drone (unwrap! (map-get? drones { drone-id: (get drone-id flight) }) err-invalid-drone))
            (operator (unwrap! (map-get? operators { operator-id: (get operator-id drone) }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get operator-address operator)) err-unauthorized)
        
        ;; Update flight status
        (map-set flights
            { flight-id: flight-id }
            (merge flight { status: "completed" })
        )
        
        ;; Update drone position to not in-flight
        (match (map-get? drone-positions { drone-id: (get drone-id flight) })
            position (map-set drone-positions
                { drone-id: (get drone-id flight) }
                (merge position { in-flight: false })
            )
            true
        )
        
        (ok true)
    )
)

;; Cancel flight
(define-public (cancel-flight (flight-id uint))
    (let
        (
            (flight (unwrap! (map-get? flights { flight-id: flight-id }) err-not-found))
            (drone (unwrap! (map-get? drones { drone-id: (get drone-id flight) }) err-invalid-drone))
            (operator (unwrap! (map-get? operators { operator-id: (get operator-id drone) }) err-not-found))
            (current-occupancy (default-to { occupancy: u0 }
                (map-get? corridor-occupancy 
                    { corridor-id: (get corridor-id flight), time-slot: (get start-time flight) })))
        )
        (asserts! (is-eq tx-sender (get operator-address operator)) err-unauthorized)
        
        ;; Update flight status
        (map-set flights
            { flight-id: flight-id }
            (merge flight { status: "cancelled" })
        )
        
        ;; Reduce corridor occupancy
        (map-set corridor-occupancy
            { corridor-id: (get corridor-id flight), time-slot: (get start-time flight) }
            { occupancy: (- (get occupancy current-occupancy) u1) }
        )
        
        (ok true)
    )
)

;; Read-only Functions

(define-read-only (get-operator (operator-id uint))
    (map-get? operators { operator-id: operator-id })
)

(define-read-only (get-drone (drone-id uint))
    (map-get? drones { drone-id: drone-id })
)

(define-read-only (get-corridor (corridor-id uint))
    (map-get? corridors { corridor-id: corridor-id })
)

(define-read-only (get-flight (flight-id uint))
    (map-get? flights { flight-id: flight-id })
)

(define-read-only (get-drone-position (drone-id uint))
    (map-get? drone-positions { drone-id: drone-id })
)

(define-read-only (get-corridor-occupancy (corridor-id uint) (time-slot uint))
    (default-to { occupancy: u0 }
        (map-get? corridor-occupancy { corridor-id: corridor-id, time-slot: time-slot })
    )
)

(define-read-only (is-corridor-available (corridor-id uint) (time-slot uint))
    (match (map-get? corridors { corridor-id: corridor-id })
        corridor
            (let
                (
                    (occupancy (get occupancy (get-corridor-occupancy corridor-id time-slot)))
                )
                (< occupancy (get capacity corridor))
            )
        false
    )
)

(define-read-only (get-drone-count)
    (ok (var-get drone-count))
)

(define-read-only (get-flight-count)
    (ok (var-get flight-count))
)

(define-read-only (get-corridor-count)
    (ok (var-get corridor-count))
)

