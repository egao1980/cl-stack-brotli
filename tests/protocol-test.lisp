(in-package #:cl-stack-brotli/tests)

(deftest protocol-br-roundtrip
  (let* ((raw (%bytes "hello compression-protocol br"))
         (enc (compression-protocol:compress raw :algorithm :br :level 5))
         (dec (compression-protocol:decompress enc :algorithm :br)))
    (ok (plusp (length enc)))
    (ok (equalp raw dec))))

(deftest protocol-br-string-input
  ;; #22: non-octet input goes through compression-protocol:ensure-octets.
  (let* ((text "héllo compression-protocol br")
         (enc (compression-protocol:compress text :algorithm :br))
         (dec (compression-protocol:decompress enc :algorithm :br)))
    (ok (equalp (compression-protocol:ensure-octets text) dec))))
