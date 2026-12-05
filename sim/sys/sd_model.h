// sd_model.h - SPI-mode SDHC card model for simulation only (x16-k325t, milestone 2).
// Attached to VERA's SPI pins, evaluated after every clk25 edge.  VERA (spictrl.v) changes MOSI on
// the falling SCK edge and samples MISO at the rising edge, so the model samples MOSI when it sees SCK
// high and presents the next MISO bit right after that rising edge.
// Commands: CMD0, CMD8, CMD55 + ACMD41, CMD58 (OCR with CCS = 1), CMD17, CMD24, CMD13, CMD12, others
// "illegal command".  The image file is read by path; writes stay in memory (the file is never changed).
// Defect hook (failing control): late_after_token = 1 inserts one extra $FF between the data token
// and the data of a read block, i.e. the data answer the KERNAL's auto-TX loop reads comes one byte late.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <vector>
#include <string>

struct SdModel {
    FILE *img = nullptr;
    uint64_t img_size = 0;
    std::map<uint32_t, std::vector<uint8_t>> written;   // block -> data
    int late_after_token = 0;
    // SPI state
    int prev_sck = 0;
    int bitn = 0;
    uint8_t rx = 0, tx = 0xFF;
    std::deque<uint8_t> out;
    uint8_t cmd[6]; int cmdn = 0;
    bool idle = true, app = false;
    // write state
    int wstate = 0; uint32_t wblock = 0; std::vector<uint8_t> wbuf;
    // statistics
    uint64_t cmds = 0, reads = 0, writes = 0, bytes = 0;
    FILE *log = nullptr;

    bool open(const char *path) {
        img = fopen(path, "rb");
        if (!img) return false;
        fseek(img, 0, SEEK_END); img_size = ftell(img); fseek(img, 0, SEEK_SET);
        return true;
    }
    void read_block(uint32_t blk, uint8_t *d) {
        auto it = written.find(blk);
        if (it != written.end()) { memcpy(d, it->second.data(), 512); return; }
        memset(d, 0, 512);
        if ((uint64_t)blk * 512 + 512 <= img_size) {
            fseek(img, (long)blk * 512, SEEK_SET);
            if (fread(d, 1, 512, img) != 512) memset(d, 0, 512);
        }
    }
    void r1(uint8_t v) { out.push_back(0xFF); out.push_back(v); }
    void command() {
        uint8_t c = cmd[0] & 0x3F;
        uint32_t arg = ((uint32_t)cmd[1] << 24) | (cmd[2] << 16) | (cmd[3] << 8) | cmd[4];
        cmds++;
        if (log) fprintf(log, "SD %sCMD%u arg %08x\n", app ? "A" : "", c, arg);
        bool was_app = app; app = false;
        if (was_app && c == 41) { idle = false; r1(0x00); return; }
        switch (c) {
        case 0:  idle = true; r1(0x01); break;
        case 8:  r1(idle ? 0x01 : 0x00); out.push_back(0x00); out.push_back(0x00); out.push_back(0x01); out.push_back(cmd[4]); break;
        case 55: app = true; r1(idle ? 0x01 : 0x00); break;
        case 58: r1(idle ? 0x01 : 0x00); out.push_back(0xC0); out.push_back(0xFF); out.push_back(0x80); out.push_back(0x00); break;
        case 13: r1(0x00); out.push_back(0x00); break;
        case 12: r1(0x00); break;
        case 16: r1(0x00); break;
        case 17: {
            reads++;
            uint8_t d[512]; read_block(arg, d);
            r1(0x00); out.push_back(0xFF); out.push_back(0xFE);
            if (late_after_token) out.push_back(0xFF);
            for (int i = 0; i < 512; i++) out.push_back(d[i]);
            out.push_back(0xFF); out.push_back(0xFF);
            break; }
        case 24: writes++; r1(0x00); wstate = 1; wblock = arg; wbuf.clear(); break;
        default: r1(0x04); break;     // illegal command
        }
    }
    void byte_in(uint8_t b) {
        bytes++;
        if (wstate == 1) {                       // waiting for the data token
            if (b == 0xFE) wstate = 2;
            return;
        }
        if (wstate == 2) {
            wbuf.push_back(b);
            if (wbuf.size() == 514) {            // 512 data + 2 CRC
                wbuf.resize(512); written[wblock] = wbuf; wstate = 0;
                out.push_back(0x05); out.push_back(0x00); out.push_back(0x00); out.push_back(0xFF);
            }
            return;
        }
        if (cmdn == 0) {
            if ((b & 0xC0) == 0x40 && out.empty()) { cmd[0] = b; cmdn = 1; }
            return;
        }
        cmd[cmdn++] = b;
        if (cmdn == 6) { cmdn = 0; command(); }
    }
    // call after each clk25 edge with the pin levels; returns MISO
    int step(int cs_n, int sck, int mosi) {
        if (cs_n) { bitn = 0; prev_sck = sck; return 1; }
        if (sck && !prev_sck) {
            rx = (rx << 1) | (mosi & 1);
            bitn++;
            if (bitn == 8) {
                bitn = 0;
                byte_in(rx);
                if (!out.empty()) { tx = out.front(); out.pop_front(); } else tx = 0xFF;
            } else tx <<= 1;
        }
        prev_sck = sck;
        return (tx >> 7) & 1;
    }
};
