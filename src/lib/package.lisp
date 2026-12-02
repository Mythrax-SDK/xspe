;;;; package.lisp - the LIB package: file formats and codecs any machine may use.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :lib
  (:use :cl :core)
  (:export
    ;; status codes, the log, staging, guest bytes (util.lisp)
    #:fmt-ok #:fmt-e-io #:fmt-e-format #:fmt-e-nokey #:fmt-e-decrypt #:fmt-e-inflate #:fmt-e-space
    #:fmt-e-unsupported #:fmt-e-notfound #:*fmt-verbose* #:say
    #:stage-base #:stage-size #:*stage-top* #:stage-reset #:stage-alloc
    #:cstr-len #:guest-zero #:guest-move #:le16 #:le32 #:bytes= #:put-literal #:upcase8
    #:bytes-equal-ci #:put-table
    ;; structs in guest memory (gstruct.lisp)
    #:define-guest-struct #:guest-sizeof #:guest-offset #:guest-ref #:guest-set
    ;; host files, the console, the command line (hosts.lisp)
    #:host-file-enoent #:host-file-ebadf #:host-file-eio #:host-file-emfile
    #:*ref-host-files* #:*ref-host-handles* #:*ref-host-args* #:ref-octets #:ref-host-file-put
    #:ref-host-file-slurp #:ref-host-string #:ref-host-file
    #:host-file-open #:host-file-size #:host-file-read #:host-file-close #:host-write-bytes #:host-arg
    ;; pads and the audio sink (hosts.lisp)
    #:host-pad-state #:host-pad-axes #:host-audio-block #:host-audio-period
    #:*ref-audio-blocks* #:*ref-audio-periods* #:*ref-audio-sum*
    ;; AES (aes.lisp)
    #:*aes-iv* #:aes-set-key #:aes-set-key-table #:aes-set-iv #:aes-set-iv-table #:aes-set-iv-zero
    #:aes-set-iv-sector #:aes-ecb-encrypt #:aes-ecb-decrypt #:aes-cbc-encrypt #:aes-cbc-decrypt #:aes-ctr
    ;; zlib and DEFLATE (inflate.lisp)
    #:inflate #:adler32 #:zlib-inflate
    ;; SHA-1, at compile time (sha1.lisp)
    #:sha1-bytes #:string-octets #:sha1-hex
    ;; ELF64 (elf.lisp)
    #:elf-magic #:pt-load #:pt-tls #:et-exec #:em-ppc64 #:elf64-shdr-size #:elf64-ehdr #:elf64-phdr
    #:*elf-low* #:*elf-high* #:elf-check #:elf-phdr #:elf-load-segments
    ;; ISO 9660 (iso.lisp)
    #:iso-sector #:*iso-raw-size* #:*iso-raw-skip* #:*iso-handle* #:*iso-sectors* #:*iso-buf* #:*iso-root-lba* #:*iso-root-size*
    #:*iso-joliet-wanted* #:*iso-joliet*
    #:*iso-file-lba* #:*iso-file-size* #:*iso-file-dir* #:*iso-rec-size*
    #:iso-read-raw #:iso-read #:iso-next-record #:iso-extents-size #:iso-find-in-dir #:iso-lookup
    #:iso-lookup-literal #:iso-attach #:iso-read-volume #:iso-volume-name-length))
