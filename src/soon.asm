;;
;; .SOON - plays the "Soon(TM)" animation on Layer 2 until a key is pressed.
;;
;; (c) M Thomason 2026.
;;
;; The streaming follows the fast card reads of gitinit2gameshit
;; (https://github.com/StalePixels/gitinit2gameshit, dev branch:
;; src/file/sp_file_map_load.c, src/file/sp_file_map_read.c) and the PLAYVID
;; player it carries (src/vidplayer). See licenses/ for their terms.
;;
;; FILE LAYOUT
;;
;;   0      - 8191   this code, padded to 8K (NextZXOS loads it at $2000)
;;   8192   - ...    the frames as a delta stream of STREAM_SECTORS sectors,
;;                   from file sector 16 (format: tools/convert.js)
;;   LICENCE_OFFSET  the licences (ASCII, CR line ends, 0 at the end), which
;;                   .soon -license prints
;;
;; HOW IT WORKS
;;
;;   NextZXOS leaves a dot command's own file open while it runs. The frames
;;   are never read through F_READ: the dot command reads the file's map of
;;   card addresses once (DISK_FILEMAP) and then streams them straight from
;;   the SD card's data port (DISK_STRMSTART / DISK_STRMEND), one stream per
;;   piece of the file on the card.
;;
;;   Layer 2 is double buffered. The hidden buffer holds the frame before
;;   last; the stream's ops for a frame change only the bytes that differ:
;;   skips, fills, and copies that go from the card into Layer 2 with INI.
;;   Where it makes the frame smaller, the frame first has the zxnDMA copy
;;   the frame on show into the hidden buffer and is coded against that.
;;   The encoder keeps every frame within 37 ms at 28 MHz (the GIF shows one
;;   every 50 ms, which is 40 or 60 ms in turn at 50 Hz). NextReg $12 flips
;;   to the new frame in the border, when it is due.
;;   Interrupts stay off while it plays; vertical blanks are counted by
;;   polling the raster line (NextReg $1E/$1F) after every sector and
;;   every 8K the DMA copies.
;;
;; MEMORY WHILE PLAYING
;;
;;   $2000-$3FFF  this code and its variables (DivMMC RAM)
;;   $6000-$7FFF  MMU3: window onto the Layer 2 page being written
;;   $8000-$9FFF  MMU4: a work page: saved palette, file map, stack
;;   $A000-$BFFF  MMU5: window onto the Layer 2 page the DMA copies into
;;
;;   All pages come from NextZXOS (IDE_BANK) and go back before the exit.
;;   Every NextReg changed, the second Layer 2 palette and the border are
;;   put back as they were.
;;

        org     $2000

;; ---------------------------------------------------------------------------
;; constants
;; ---------------------------------------------------------------------------

defc M_GETHANDLE    = $8d
defc M_P3DOS        = $94
defc F_READ         = $9d
defc F_SEEK         = $9f
defc DISK_FILEMAP   = $85
defc DISK_STRMSTART = $86
defc DISK_STRMEND   = $87
defc IDE_BANK       = $01bd

defc PORT_NR_SEL    = $243b
defc PORT_NR_DAT    = $253b
defc PORT_SD_DATA   = $eb
defc PORT_DMA       = $6b               ; zxnDMA

defc BORDCR         = $5c48

defc DATA_SECTOR    = 16                ; the stream starts 8K into the file
defc NEED_SECTORS   = DATA_SECTOR + STREAM_SECTORS
defc LICENCE_OFFSET = 8192 + STREAM_SECTORS * 512
defc LICENCE_CHUNK  = 256

defc L2WIN          = $6000             ; MMU3
defc COPYWIN        = $a000             ; MMU5
defc WORK           = $8000             ; MMU4
defc PAL_SAVE       = WORK              ; 512 bytes: Layer 2 palette 2
defc PROBE          = WORK + $200       ; 1-byte read buffer
defc MAP            = WORK + $210       ; file map: 6 bytes an entry
defc MAP_MAX        = 900
defc STACK_TOP      = WORK + $2000

defc RUN_PAGES      = 12                ; two Layer 2 buffers of 6 pages

;; ---------------------------------------------------------------------------
;; entry: HL = command line arguments, or 0
;; ---------------------------------------------------------------------------

start:
        ld      (saved_sp),sp
        ld      (saved_ix),ix

        ld      a,h
        or      l
        jr      z,play
        call    parse_args              ; returns only when there are none

play:
        ld      a,i                     ; P/V = IFF2
        ld      a,0
        jp      po,ints_off
        inc     a
ints_off:
        ld      (ints_on),a
        di

        ld      a,$07                   ; CPU speed
        call    nr_read
        and     3
        ld      (old_speed),a
        nextreg $07,3                   ; 28 MHz

        ;; RAM: one work page, then a run of 12 pages for Layer 2.
        ;; NextZXOS hands pages out from the top of RAM down, so keep
        ;; allocating until the last RUN_PAGES pages counted down one by one
        ;; and the lowest is even (a 16K bank starts on an even page).

        call    alloc_page
        jp      nc,err_memory
        ld      (work_page),a

        ld      a,$ff
        ld      (seq_page),a
        xor     a
        ld      (run_len),a
alloc_loop:
        call    alloc_page
        jp      nc,err_memory
        ld      b,a
        ld      a,(seq_page)
        cp      b
        ld      a,(run_len)
        jr      z,alloc_next
        xor     a
alloc_next:
        inc     a
        ld      (run_len),a
        ld      a,b
        dec     a
        ld      (seq_page),a
        ld      a,(run_len)
        cp      RUN_PAGES
        jr      c,alloc_loop
        bit     0,b
        jr      nz,alloc_loop
        ld      a,b
        ld      (buf_a),a
        add     a,6
        ld      (buf_b),a

        ;; map the work page at $8000 and move the stack into it

        ld      a,$53
        call    nr_read
        ld      (old_mmu3),a
        ld      a,$54
        call    nr_read
        ld      (old_mmu4),a
        ld      a,$55
        call    nr_read
        ld      (old_mmu5),a
        ld      a,(work_page)
        nextreg $54,a
        ld      sp,STACK_TOP
        ld      a,1
        ld      (mmu_on),a

        call    load_map
        ld      hl,DATA_SECTOR          ; where the stream starts
        ld      de,start_pos
        call    find_sector
        ld      hl,DATA_SECTOR + LOOP_SECTOR
        ld      de,loop_pos             ; and where its loop starts
        call    find_sector
        call    wait_no_key             ; the ENTER that ran us may still be down

        call    save_display
        call    setup_display

;; ---------------------------------------------------------------------------
;; play: stream a frame into the hidden buffer, wait until it is due, flip
;; ---------------------------------------------------------------------------

        ld      a,$05                   ; 50 or 60 Hz: one vblank in 1/300 s
        call    nr_read
        and     4
        ld      a,6
        jr      z,set_vblank
        dec     a
set_vblank:
        ld      (vblank_units),a

        ld      hl,0
        ld      (budget),hl
        xor     a
        ld      (frame),a
        ld      a,(buf_a)
        ld      (back_page),a
        ld      hl,STREAM_SECTORS
        ld      (sectors_left),hl
        ld      hl,start_pos
        call    set_pos
        call    sector_begin

frame_loop:
        call    decode_frame

pace:
        call    key_pressed
        jp      nz,finish_ok
        call    poll_vblank
        ld      a,(in_border)           ; flip only in the border,
        or      a
        jr      z,pace
        ld      hl,(budget)             ; and only once the frame is due
        bit     7,h
        jr      nz,flip
        ld      a,h
        or      l
        jr      nz,pace

flip:
        ld      a,(back_page)
        srl     a                       ; 8K page -> 16K bank
        nextreg $12,a

        ld      a,(l2_on)               ; Layer 2 on once the first frame is in
        or      a
        jr      nz,flip_done
        inc     a
        ld      (l2_on),a
        ld      a,(old_69)
        or      $80
        nextreg $69,a
flip_done:

        ld      a,(frame)               ; budget += this frame's display time
        ld      e,a
        ld      d,0
        ld      hl,delays
        add     hl,de
        ld      e,(hl)
        ld      hl,(budget)
        add     hl,de
        ld      (budget),hl

        ld      a,(buf_a)               ; draw into the other buffer next
        ld      b,a
        ld      a,(buf_b)
        xor     b
        ld      b,a
        ld      a,(back_page)
        xor     b
        ld      (back_page),a

        ld      a,(frame)               ; (the stream loops by itself)
        inc     a
        cp      FRAMES
        jr      c,next_frame
        xor     a
next_frame:
        ld      (frame),a
        jp      frame_loop

;; ---------------------------------------------------------------------------
;; exits
;; ---------------------------------------------------------------------------

err_memory:
        ld      hl,msg_memory
        jr      finish
err_map:
        ld      hl,msg_map
        jr      finish
err_short:
        ld      hl,msg_short
        jr      finish
err_stream:
        ld      hl,msg_stream
        jr      finish

finish_ok:
        ld      hl,0

        ;; HL = 0, or an error message (last character with bit 7 set)
finish:
        di
        ld      (exit_msg),hl
        ld      a,(stream_open)
        or      a
        call    nz,stream_end
        ld      a,(display_on)
        or      a
        call    nz,restore_display      ; needs the work page: before MMU4
        ld      a,(mmu_on)
        or      a
        jr      z,finish_mmu
        ld      a,(old_mmu3)
        nextreg $53,a
        ld      a,(old_mmu4)
        nextreg $54,a
        ld      a,(old_mmu5)
        nextreg $55,a
finish_mmu:
        ld      sp,(saved_sp)
        call    free_pages
        call    wait_no_key             ; keep the key out of the editor
        ld      a,(old_speed)
        nextreg $07,a
        ld      ix,(saved_ix)

        ld      hl,(exit_msg)
        ld      a,(ints_on)
        or      a
        jr      z,finish_ret
        ei
finish_ret:
        ld      a,h
        or      l
        ret     z                       ; Fc = 0: success
        xor     a                       ; A = 0, Fc = 1: HL = our message
        scf
        ret

;; ---------------------------------------------------------------------------
;; command line: -v version, -license licences, -? or -help this help;
;; anything else prints the help too. None of these change the machine's
;; state, so a BREAK at a scroll? prompt is safe.
;; ---------------------------------------------------------------------------

parse_args:
        ld      a,(hl)
        cp      ' '
        jr      nz,parse_first
        inc     hl
        jr      parse_args
parse_first:
        call    is_end
        ret     z                       ; no arguments: play
        ld      de,kw_v
        call    match
        jr      z,version
        ld      de,kw_license
        call    match
        jr      z,licence
        ld      de,kw_q
        call    match
        jr      z,help
        ld      de,kw_help
        call    match
        jr      z,help
help:
        ld      hl,msg_help
        jr      print_exit
version:
        ld      hl,msg_version
print_exit:
        call    print
args_done:
        ld      sp,(saved_sp)
        ld      ix,(saved_ix)
        and     a                       ; Fc = 0
        ret

        ;; Z when the argument at HL is the keyword at DE (lower case,
        ;; 0-terminated), in any case, followed by a space or the end.
        ;; Keeps HL.
match:
        push    hl
match_loop:
        ld      a,(de)
        or      a
        jr      z,match_end
        ld      c,a
        ld      a,(hl)
        cp      'A'
        jr      c,match_cmp
        cp      'Z'+1
        jr      nc,match_cmp
        or      $20
match_cmp:
        cp      c
        jr      nz,match_out
        inc     hl
        inc     de
        jr      match_loop
match_end:
        ld      a,(hl)
        cp      ' '
        call    nz,is_end
match_out:
        pop     hl
        ret

        ;; Prints the licences from the end of our own file, a chunk at a
        ;; time through a buffer in this 8K (NextZXOS lets a dot command
        ;; read its own file into its own area).
licence:
        rst     $08
        defb    M_GETHANDLE
        ld      (handle),a
        ld      bc,LICENCE_OFFSET >> 16
        ld      de,LICENCE_OFFSET & $ffff
        ld      hl,0                    ; from the start of the file
        push    hl
        pop     ix
        rst     $08
        defb    F_SEEK
        jr      c,licence_err
licence_read:
        ld      a,(handle)
        ld      hl,licence_buf
        push    hl
        pop     ix
        ld      bc,LICENCE_CHUNK
        rst     $08
        defb    F_READ
        jr      c,licence_err
        ld      a,b
        or      c
        jr      z,args_done             ; end of the file
        ld      hl,licence_buf
licence_char:
        ld      a,(hl)
        or      a
        jr      z,args_done             ; end of the text
        push    hl
        push    bc
        rst     $10
        pop     bc
        pop     hl
        inc     hl
        dec     bc
        ld      a,b
        or      c
        jr      nz,licence_char
        jr      licence_read
licence_err:
        ld      sp,(saved_sp)
        ld      ix,(saved_ix)
        ld      hl,msg_licence
        xor     a                       ; A = 0, Fc = 1: HL = our message
        scf
        ret

        ;; Z when A ends the command line (0, CR or ':')
is_end:
        or      a
        ret     z
        cp      $0d
        ret     z
        cp      ':'
        ret

        ;; prints the 0-terminated string at HL
print:
        ld      a,(hl)
        or      a
        ret     z
        rst     $10
        inc     hl
        jr      print

;; ---------------------------------------------------------------------------
;; NextReg and keyboard helpers
;; ---------------------------------------------------------------------------

        ;; A = NextReg number -> A = its value. Uses BC.
nr_read:
        ld      bc,PORT_NR_SEL
        out     (c),a
        inc     b
        in      a,(c)
        ret

        ;; NZ when any key is down
key_pressed:
        xor     a
        in      a,($fe)
        cpl
        and     $1f
        ret

wait_no_key:
        call    key_pressed
        jr      nz,wait_no_key
        ret

        ;; Counts vertical blanks without interrupts: called often enough
        ;; (every sector, at most ~0.6 ms) never to miss the border, which lasts at
        ;; least 4 ms. On the step from the picture into the bottom border,
        ;; the time left for the frame on show goes down by one vblank.
        ;; The low byte of the line is read first, so a line counter that
        ;; moves on between the two reads cannot look like a new border.
        ;; Keeps HL. Uses AF, BC, DE.
poll_vblank:
        ld      bc,PORT_NR_SEL
        ld      a,$1f                   ; line, low 8 bits
        out     (c),a
        inc     b
        in      a,(c)
        cp      192
        jr      nc,pv_border
        dec     b
        ld      a,$1e                   ; line, bit 8
        out     (c),a
        inc     b
        in      a,(c)
        and     1
        jr      nz,pv_border
        ld      (in_border),a           ; in the picture
        ret
pv_border:
        ld      a,(in_border)
        or      a
        ret     nz
        inc     a
        ld      (in_border),a
        push    hl
        ld      hl,(budget)
        ld      a,(vblank_units)
        ld      e,a
        ld      d,0
        or      a
        sbc     hl,de
        ld      (budget),hl
        pop     hl
        ret

;; ---------------------------------------------------------------------------
;; RAM pages (IDE_BANK through M_P3DOS: parameters in the alternate set)
;; ---------------------------------------------------------------------------

        ;; Fc = 1 and A = a new 8K page, or Fc = 0 when there are none
alloc_page:
        ld      a,(n_pages)
        cp      MAX_PAGES
        ret     nc                      ; table full: as good as none
        ld      hl,$0001                ; H = ZX memory, L = allocate
        push    hl
        pop     ix
        exx
        ld      de,IDE_BANK
        ld      c,7
        rst     $08
        defb    M_P3DOS
        di
        ret     nc
        ld      a,(n_pages)             ; remember it, to give it back
        ld      l,a
        ld      h,0
        inc     a
        ld      (n_pages),a
        ld      bc,pages
        add     hl,bc
        ld      (hl),e
        ld      a,e
        scf
        ret

free_pages:
        ld      a,(n_pages)
        or      a
        ret     z
        dec     a
        ld      (n_pages),a
        ld      l,a
        ld      h,0
        ld      bc,pages
        add     hl,bc
        ld      e,(hl)                  ; E = the page
        ld      hl,$0003                ; H = ZX memory, L = free
        push    hl
        pop     ix
        exx
        ld      de,IDE_BANK
        ld      c,7
        rst     $08
        defb    M_P3DOS
        di
        jr      free_pages

;; ---------------------------------------------------------------------------
;; the file map (after sp_file_map_load)
;; ---------------------------------------------------------------------------

        ;; Reads the map of card addresses of our own file into MAP. NextZXOS
        ;; starts the map at the sector it holds as current: the first one,
        ;; after a seek to 0 and a read of one byte.
load_map:
        rst     $08
        defb    M_GETHANDLE
        di
        ld      (handle),a
        or      a
        jp      z,err_map

        ld      bc,0                    ; seek to 0 from the start
        ld      de,0
        ld      hl,0
        push    hl
        pop     ix
        rst     $08
        defb    F_SEEK
        di
        jp      c,err_map

        ld      a,(handle)
        ld      hl,PROBE
        push    hl
        pop     ix
        ld      bc,1
        rst     $08
        defb    F_READ
        di
        jp      c,err_map

        ld      hl,MAP
        ld      (map_end),hl
        ld      hl,MAP_MAX
        ld      (map_room),hl
lm_loop:
        ld      de,(map_room)
        ld      a,d
        or      e
        jp      z,err_map               ; too many pieces: .DEFRAG the file
        ld      hl,(map_end)
        push    hl
        pop     ix
        ld      a,(handle)
        rst     $08
        defb    DISK_FILEMAP
        di
        jp      c,err_map
        ld      b,a                     ; card flags
        ld      hl,(map_room)
        or      a
        sbc     hl,de                   ; HL = entries returned
        ld      a,h
        or      l
        jr      z,lm_done
        ld      a,b
        ld      (card_flags),a
        ld      (map_room),de
        ld      b,h
        ld      c,l
        add     hl,hl
        add     hl,bc
        add     hl,hl                   ; x6
        ld      de,(map_end)
        add     hl,de
        ld      (map_end),hl
        jr      lm_loop
lm_done:

        ;; the map must cover the frames: sum the sectors (24 bits)
        ld      ix,MAP
        ld      hl,0
        ld      c,0
lm_sum:
        push    hl
        ld      de,(map_end)
        push    ix
        pop     hl
        or      a
        sbc     hl,de
        pop     hl
        jr      nc,lm_summed
        ld      e,(ix+4)
        ld      d,(ix+5)
        add     hl,de
        jr      nc,lm_sum_nc
        inc     c
lm_sum_nc:
        ld      de,6
        add     ix,de
        jr      lm_sum
lm_summed:
        ld      a,c
        or      a
        ret     nz                      ; 64K sectors or more: plenty
        ld      de,NEED_SECTORS
        sbc     hl,de                   ; Fc = 0 from the or
        jp      c,err_short
        ret

        ;; Finds file sector HL on the card and stores the place at DE:
        ;; map entry (2), card address (4), sectors left in the entry (2).
find_sector:
        push    de
        ld      ix,MAP
fs_loop:
        push    hl                      ; HL = sectors still to skip
        ld      de,(map_end)
        push    ix
        pop     hl
        or      a
        sbc     hl,de
        pop     hl
        jp      nc,err_short            ; ran off the end of the map
        ld      e,(ix+4)
        ld      d,(ix+5)                ; DE = sectors in this entry
        or      a
        sbc     hl,de
        jr      c,fs_found              ; the sector is in this entry
        ld      de,6
        add     ix,de
        jr      fs_loop
fs_found:
        add     hl,de                   ; HL = skip again
        ex      de,hl                   ; DE = skip, HL = entry sectors
        or      a
        sbc     hl,de
        ld      (fs_left),hl
        ;; address = entry address + skip (block addressing)
        ;;                         or skip * 512 (byte addressing)
        ld      hl,0                    ; HL:BC = what to add
        ld      b,d
        ld      c,e
        ld      a,(card_flags)
        and     2
        jr      nz,fs_add
        ld      a,e                     ; skip << 9
        add     a,a
        ld      b,a
        ld      c,0
        ld      a,d
        rl      e                       ; bit 7 of the skip -> carry
        rla
        ld      l,a
        rl      h
fs_add:
        ld      a,(ix+0)
        add     a,c
        ld      c,a
        ld      a,(ix+1)
        adc     a,b
        ld      b,a
        ld      a,(ix+2)
        adc     a,l
        ld      e,a
        ld      a,(ix+3)
        adc     a,h
        ld      d,a                     ; DE:BC = the card address
        pop     hl                      ; the place
        ld      a,ixl
        ld      (hl),a
        inc     hl
        ld      a,ixh
        ld      (hl),a
        inc     hl
        ld      (hl),c
        inc     hl
        ld      (hl),b
        inc     hl
        ld      (hl),e
        inc     hl
        ld      (hl),d
        inc     hl
        ld      de,(fs_left)
        ld      (hl),e
        inc     hl
        ld      (hl),d
        ret

;; ---------------------------------------------------------------------------
;; streaming (after sp_file_map_read and PLAYVID)
;; ---------------------------------------------------------------------------

        ;; Moves the stream to the place at HL (start_pos or loop_pos); the
        ;; next sector_begin starts a stream there
set_pos:
        push    hl
        ld      a,(stream_open)
        or      a
        call    nz,stream_end
        pop     hl
        ld      de,map_cur
        ld      bc,8
        ldir
        ret

        ;; DISK_STRMSTART at cur_addr. A dot command passes the card address
        ;; in HLDE. Flags bit 7 clear: the call waits for the first token.
stream_start:
        ld      de,(cur_addr)
        ld      hl,(cur_addr+2)
        ld      bc,(frag_left)
        ld      a,(card_flags)
        and     $7f
        rst     $08
        defb    DISK_STRMSTART
        di
        jp      c,err_stream
        ld      a,1
        ld      (stream_open),a
        ret

stream_end:
        ld      a,(card_flags)
        rst     $08
        defb    DISK_STRMEND
        di
        xor     a
        ld      (stream_open),a
        ret

        ;; Moves on to the next piece of the file on the card
next_entry:
        ld      hl,(map_cur)
        ld      de,6
        add     hl,de
        ld      (map_cur),hl
        ex      de,hl
        ld      hl,(map_end)
        or      a
        sbc     hl,de
        jp      z,err_short
        jp      c,err_short
        ex      de,hl
        ld      de,cur_addr
        ld      bc,4
        ldir
        ld      e,(hl)
        inc     hl
        ld      d,(hl)
        ld      (frag_left),de
        ret

        ;; Gets the next sector going: waits for its token, or first starts a
        ;; stream (at the start, at the end of a piece of the file, or after
        ;; set_pos). Keeps HL; sets C and IXH for the op loop.
sector_begin:
        push    hl
        ld      a,(stream_open)
        or      a
        jr      z,sb_start
        ld      hl,(frag_left)
        ld      a,h
        or      l
        jr      nz,sb_token
        call    stream_end              ; the end of this piece of the file
        call    next_entry
sb_start:
        call    stream_start            ; waits for the first token itself
        jr      sb_done
sb_token:
        ld      c,PORT_SD_DATA          ; the card sends $FF until the token
sb_wait:
        in      a,(c)
        cp      $ff
        jr      z,sb_wait
        cp      $fe
        jp      nz,err_stream
sb_done:
        pop     hl
        ld      c,PORT_SD_DATA
        ld      ixh,op_table / 256
        ret

;; ---------------------------------------------------------------------------
;; drawing a frame
;; ---------------------------------------------------------------------------

        ;; The zxnDMA copies the buffer on show into the hidden one, 8K at a
        ;; time (about 1.2 ms each, while the CPU waits), polling the raster
        ;; between pages. The page on show is at MMU3, the hidden one at MMU5.
copy_shown:
        ld      a,(buf_a)
        ld      b,a
        ld      a,(buf_b)
        xor     b
        ld      b,a
        ld      a,(back_page)
        ld      e,a                     ; E = hidden page
        xor     b
        ld      d,a                     ; D = page on show
        ld      b,6
cs_page:
        push    bc
        push    de
        ld      a,d
        nextreg $53,a
        ld      a,e
        nextreg $55,a
        ld      hl,dma_copy
        ld      bc,(dma_copy_end - dma_copy) * 256 + PORT_DMA
        otir
cs_wait:
        ld      a,$bf                   ; read the status byte
        out     (c),a
        in      a,(c)
        and     $20                     ; clear at the end of the block
        jr      nz,cs_wait
        call    poll_vblank
        pop     de
        pop     bc
        inc     d
        inc     e
        djnz    cs_page
        ret

dma_copy:
        defb    $83                     ; disable
        defb    $7d                     ; WR0: A start and length follow, A -> B
        defw    L2WIN                   ; A: MMU3
        defw    8192
        defb    $54, $02                ; WR1: A memory, counts up; cycle length 2
        defb    $50, $02                ; WR2: B memory, counts up; cycle length 2
        defb    $ad                     ; WR4: continuous, B start follows
        defw    COPYWIN                 ; B: MMU5
        defb    $82                     ; WR5: stop at the end of the block
        defb    $cf                     ; load
        defb    $87                     ; enable
dma_copy_end:

        ;; Plays one frame's ops (format: tools/convert.js) from the stream
        ;; into the hidden buffer.
        ;; In the op loop: C = the card's data port, HL = where the next byte
        ;; goes (MMU3), IXH = op_table's page, E = a fill's value. The port
        ;; must not be read again within 16 T-states of the last read.
decode_frame:
        ld      a,(back_page)
        ld      (dec_page),a
        nextreg $53,a
        ld      hl,L2WIN
        ld      c,PORT_SD_DATA
        ld      ixh,op_table / 256
op_next:
        in      a,(c)
        add     a,a
        jr      nc,op_small             ; $00-$7F
        jp      m,op_fill               ; $C0-$FD
        ld      ixl,a                   ; $80-$BD: copy, into the INIs
        jp      (ix)
op_fill:
        in      e,(c)                   ; the value
        ld      ixl,a                   ; into the stores
        jp      (ix)
op_small:
        jr      z,op_sector             ; $00
        cp      $7d * 2
        jr      nc,op_special
        rrca                            ; $01-$7C: skip that many bytes
        add     hl,a
        jp      op_next
op_special:
        jr      z,op_dma                ; $7D
        cp      $7e * 2
        ret     z                       ; $7E: the end of the frame
        ld      a,(dec_page)            ; $7F: on to the next 8K page
        inc     a
        ld      (dec_page),a
        nextreg $53,a
        ld      hl,L2WIN
        jp      op_next

op_dma:                                 ; $7D, first in a frame: copy the
        push    hl                      ; frame on show into this buffer
        call    copy_shown
        ld      a,(dec_page)
        nextreg $53,a
        pop     hl
        ld      c,PORT_SD_DATA
        ld      ixh,op_table / 256
        jp      op_next

op_sector:                              ; $00: the end of the sector
        in      e,(c)
        nop
        in      d,(c)                   ; DE = padding to drop
os_pad:
        ld      a,d
        or      e
        jr      z,os_crc
        in      a,(c)
        dec     de
        jr      os_pad
os_crc:
        in      a,(c)                   ; CRC
        nop
        in      a,(c)
        push    hl
        ld      hl,(frag_left)
        dec     hl
        ld      (frag_left),hl
        ld      hl,(sectors_left)
        dec     hl
        ld      (sectors_left),hl
        ld      a,h
        or      l
        jr      nz,os_poll
        ld      hl,STREAM_SECTORS - LOOP_SECTOR
        ld      (sectors_left),hl       ; the end of the stream: back to the
        ld      hl,loop_pos             ; start of the loop
        call    set_pos
os_poll:
        call    poll_vblank
        pop     hl
        call    sector_begin
        jp      op_next

        ;; Copy and fill ops jump into this table at (op x 2) AND $FF, which
        ;; leaves exactly the right number of INIs or stores before the jump
        ;; back: copy $BE - op bytes, or fill $FE - op bytes.
        ALIGN   256
op_table:
        REPT    62
        ini                             ; 16 T-states: the port's own pace
        ENDR
        jp      op_next                 ; at $7C
        defb    0
        REPT    62
        ld      (hl),e
        inc     hl
        ENDR
        jp      op_next                 ; at $FC
        defb    0

;; ---------------------------------------------------------------------------
;; display state (after PLAYVID's state.c)
;; ---------------------------------------------------------------------------

save_display:
        ld      hl,saved_regs
        ld      de,nr_list
sd_regs:
        ld      a,(de)
        or      a
        jr      z,sd_regs_done
        call    nr_read
        ld      (hl),a
        inc     hl
        inc     de
        jr      sd_regs
sd_regs_done:
        ;; Layer 2 clip window: read and write back each of the four
        nextreg $1c,1
        ld      hl,saved_clip
        ld      b,4
sd_clip:
        push    bc
        ld      a,$18
        call    nr_read
        ld      (hl),a
        nextreg $18,a
        inc     hl
        pop     bc
        djnz    sd_clip

        ;; Layer 2 palette 2, which we take over
        ld      a,(old_43)
        and     $0f
        or      $50
        nextreg $43,a
        ld      hl,PAL_SAVE
        ld      e,0
sd_pal:
        ld      a,e
        nextreg $40,a
        ld      a,$41
        call    nr_read
        ld      (hl),a
        inc     hl
        ld      a,$44
        call    nr_read
        ld      (hl),a
        inc     hl
        inc     e
        jr      nz,sd_pal

        ld      a,1
        ld      (display_on),a
        ret

setup_display:
        xor     a
        out     ($fe),a                 ; black border
        nextreg $70,0                   ; Layer 2 256x192, palette offset 0
        nextreg $16,0                   ; no scroll
        nextreg $17,0
        nextreg $71,0
        nextreg $14,TRANS_COLOUR        ; a colour no pixel uses
        ld      a,(old_15)
        and     $e3                     ; layers S L U
        nextreg $15,a
        nextreg $1c,1                   ; clip to the whole screen
        nextreg $18,0
        nextreg $18,255
        nextreg $18,0
        nextreg $18,191

        ld      a,(old_43)              ; write palette 2, Layer 2 shows it
        and     $0b
        or      $54
        nextreg $43,a
        nextreg $40,0
        ld      hl,palette
        ld      b,0
su_pal:
        ld      a,(hl)
        nextreg $44,a
        inc     hl
        ld      a,(hl)
        nextreg $44,a
        inc     hl
        djnz    su_pal
        ret

restore_display:
        ld      a,(old_69)              ; Layer 2 back as it was first
        nextreg $69,a

        ld      a,(old_43)
        and     $0f
        or      $50
        nextreg $43,a
        nextreg $40,0
        ld      hl,PAL_SAVE
        ld      b,0
rd_pal:
        ld      a,(hl)
        nextreg $44,a
        inc     hl
        ld      a,(hl)
        nextreg $44,a
        inc     hl
        djnz    rd_pal

        nextreg $1c,1
        ld      hl,saved_clip
        ld      b,4
rd_clip:
        ld      a,(hl)
        nextreg $18,a
        inc     hl
        djnz    rd_clip

        ld      hl,saved_regs
        ld      de,nr_list
rd_regs:
        ld      a,(de)
        or      a
        jr      z,rd_regs_done
        ld      bc,PORT_NR_SEL
        out     (c),a
        inc     b
        ld      a,(hl)
        out     (c),a
        inc     hl
        inc     de
        jr      rd_regs
rd_regs_done:
        ld      a,(BORDCR)
        rra
        rra
        rra
        and     7
        out     ($fe),a

        xor     a
        ld      (display_on),a
        ret

;; ---------------------------------------------------------------------------
;; text
;; ---------------------------------------------------------------------------

msg_version:
        defm    ".SOON", 13
        defm    "For all your Spectrum Next timescales", 13
        defm    "(c) M Thomason 2026.", 13
        defb    13
        defm    "Uses code from https://github.com/StalePixels/gitinit2gameshit", 13
        defb    0

msg_help:
        defm    ".SOON plays the Soon animation", 13
        defm    "until a key is pressed.", 13
        defb    13
        defm    ".soon           play", 13
        defm    ".soon -v        version", 13
        defm    ".soon -license  licences", 13
        defm    ".soon -? -help  this help", 13
        defb    0

kw_v:           defm    "-v", 0
kw_license:     defm    "-license", 0
kw_q:           defm    "-?", 0
kw_help:        defm    "-help", 0

msg_memory:     defm    "Out of memor", 'y' | $80
msg_map:        defm    "Cannot map .SOON fil", 'e' | $80
msg_short:      defm    ".SOON file too shor", 't' | $80
msg_stream:     defm    "SD card stream erro", 'r' | $80
msg_licence:    defm    "Cannot read licence", 's' | $80

;; ---------------------------------------------------------------------------
;; variables
;; ---------------------------------------------------------------------------

        ;; NextRegs saved and put back, 0-terminated; old_xx below must stay
        ;; in this order
nr_list:        defb    $12, $14, $15, $16, $17, $43, $40, $69, $70, $71, 0
saved_regs:
old_12:         defb    0
old_14:         defb    0
old_15:         defb    0
old_16:         defb    0
old_17:         defb    0
old_43:         defb    0
old_40:         defb    0
old_69:         defb    0
old_70:         defb    0
old_71:         defb    0
saved_clip:     defs    4

saved_sp:       defw    0
saved_ix:       defw    0
exit_msg:       defw    0
ints_on:        defb    0
old_speed:      defb    0
old_mmu3:       defb    0
old_mmu4:       defb    0
old_mmu5:       defb    0
mmu_on:         defb    0
display_on:     defb    0
l2_on:          defb    0

defc MAX_PAGES = 224
n_pages:        defb    0
pages:          defs    MAX_PAGES
work_page:      defb    0
seq_page:       defb    0
run_len:        defb    0
buf_a:          defb    0
buf_b:          defb    0
back_page:      defb    0

handle:         defb    0
card_flags:     defb    0
map_end:        defw    0
map_room:       defw    0
        ;; places in the stream: map entry, card address, sectors left in
        ;; the entry; the current place is kept in the same order
fs_left:        defw    0
start_pos:      defs    8
loop_pos:       defs    8
map_cur:        defw    0
cur_addr:       defs    4
frag_left:      defw    0
sectors_left:   defw    0               ; until the end of the stream
dec_page:       defb    0               ; Layer 2 page being drawn into
stream_open:    defb    0

licence_buf:    defs    LICENCE_CHUNK

frame:          defb    0
budget:         defw    0               ; 1/300 s until the next frame is due
vblank_units:   defb    0
in_border:      defb    0

        INCLUDE "soon_data.inc"

;; pad to exactly 8K: the frames start at file offset 8192
code_end:
        defs    8192 - (code_end - start)
