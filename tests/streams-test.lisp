(in-package #:cl-stack-brotli/tests)

(deftest decompressing-stream-round-trip
  (let* ((raw (%bytes "stream decompress via gray"))
         (enc (compress raw :quality 5)))
    (with-open-stream (src (make-octet-input-stream enc))
      (with-open-stream (in (make-decompressing-stream src))
        (ok (typep in 'brotli-decompressing-stream))
        (ok (equalp raw (%read-all in)))))))

(deftest compressing-stream-then-buffer-decode
  (let ((raw (%bytes "compressing stream output")))
    (with-open-stream (src (make-octet-input-stream raw))
      (with-open-stream (cin (make-compressing-stream src :quality 4))
        (ok (typep cin 'brotli-compressing-stream))
        (let ((enc (%read-all cin)))
          (ok (plusp (length enc)))
          (ok (equalp raw (decompress enc))))))))

(deftest stream-to-stream-round-trip
  (let ((raw (%bytes "pull compress then pull decompress")))
    (with-open-stream (plain (make-octet-input-stream raw))
      (with-open-stream (cin (make-compressing-stream plain :quality 3))
        (with-open-stream (din (make-decompressing-stream cin))
          (ok (equalp raw (%read-all din))))))))

(deftest decompressing-stream-large
  (let* ((raw (make-array 20000 :element-type '(unsigned-byte 8)
                          :initial-element 42))
         (enc (compress raw :quality 2)))
    (with-open-stream (src (make-octet-input-stream enc))
      (with-open-stream (in (make-decompressing-stream src))
        (ok (equalp raw (%read-all in 1024)))))))

(deftest bulk-stream-and-one-shot-sizes
  "#16: pinned Lisp stream buffers with bulk READ-SEQUENCE; builder-backed one-shot decompress."
  (let* ((n 300007)
         (raw (let ((v (make-array n :element-type '(unsigned-byte 8))))
                (dotimes (i n v) (setf (aref v i) (mod (* i 31) 256)))))
         (enc (cl-stack-brotli:compress raw :quality 5)))
    (ok (equalp raw (cl-stack-brotli:decompress enc)) "one-shot, several output chunks")
    (dolist (chunk '(1 7 4096 131073))
      (with-open-stream (in (cl-stack-brotli:make-decompressing-stream (make-octet-input-stream enc)))
        (let ((out (make-array n :element-type '(unsigned-byte 8))) (i 0))
          (loop for got = (read-sequence out in :start i :end (min n (+ i chunk)))
                until (= got i) do (setf i got))
          (ok (and (= i n) (equalp raw out)) (format nil "chunk ~D" chunk)))))
    (with-open-stream (in (cl-stack-brotli:make-compressing-stream (make-octet-input-stream raw) :quality 5))
      (let ((z (make-array (* 2 n) :element-type '(unsigned-byte 8))))
        (let ((len (read-sequence z in)))
          (ok (equalp raw (cl-stack-brotli:decompress (subseq z 0 len))) "compressing stream"))))))
