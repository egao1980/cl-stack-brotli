(in-package #:cl-stack-brotli/tests)

;;; Each flushed Brotli block decodes before the sender sends the next
;;; (http-protocol#47). The paced source signals WOULD-BLOCK on any read
;;; past the chunks it has released.

(defun %paced-br (make-stream)
  (let* ((source (compression-protocol/testing:make-paced-source
                  (compression-protocol/testing:flushed-chunks :br)))
         (stream (funcall make-stream source))
         (events compression-protocol/testing:*paced-events*))
    (loop for event in events
          for n from 1
          do (ok (equalp (compression-protocol/testing:read-available-octets stream)
                         event)
                 (format nil "event ~D before the next block" n))
             (ok (not (listen stream)) "LISTEN is false while the sender pauses")
             (compression-protocol/testing:release-chunk source)
             (when (< n (length events))
               (ok (listen stream) "LISTEN is true once the next block is there")))
    (ok (zerop (length (compression-protocol/testing:read-available-octets stream)))
        "0 octets at the end")))

(deftest brotli-stream-decodes-each-flushed-block
  (testing "make-decompressing-stream"
    (%paced-br #'make-decompressing-stream))
  (testing "compression-protocol :br"
    (%paced-br (lambda (source)
                 (compression-protocol:make-decompressing-stream source :algorithm :br)))))

(deftest brotli-read-sequence-still-fills-or-ends
  (let* ((source (compression-protocol/testing:make-paced-source
                  (compression-protocol/testing:flushed-chunks :br)))
         (stream (make-decompressing-stream source))
         (all (apply #'concatenate '(vector (unsigned-byte 8))
                     compression-protocol/testing:*paced-events*)))
    (ok (signals (%read-all stream) 'compression-protocol/testing:would-block)
        "READ-SEQUENCE waits for the whole buffer")
    (let* ((source (compression-protocol/testing:make-paced-source
                    (compression-protocol/testing:flushed-chunks :br) :released 4))
           (stream (make-decompressing-stream source)))
      (ok (equalp (%read-all stream) all)))))
