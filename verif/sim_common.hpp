#ifndef SIM_COMMON_HPP
#define SIM_COMMON_HPP

#include <elf.h>

#include <cstdint>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <vector>

namespace sim_common {

constexpr uint32_t kImemBase = 0x00000000u;
constexpr uint32_t kImemSize = 64u * 1024u;
constexpr uint32_t kDmemBase = 0x80000000u;
constexpr uint32_t kDmemSize = 64u * 1024u;

inline uint32_t read_u32_le(const std::vector<uint8_t>& mem, uint32_t off) {
    return static_cast<uint32_t>(mem[off]) |
           (static_cast<uint32_t>(mem[off + 1]) << 8) |
           (static_cast<uint32_t>(mem[off + 2]) << 16) |
           (static_cast<uint32_t>(mem[off + 3]) << 24);
}

inline bool load_elf32(const std::string& path,
                       std::vector<uint8_t>& imem,
                       std::vector<uint8_t>& dmem) {
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) {
        std::cerr << "Failed to open ELF: " << path << "\n";
        return false;
    }
    std::streamsize size = ifs.tellg();
    ifs.seekg(0, std::ios::beg);
    std::vector<uint8_t> buf(static_cast<size_t>(size));
    if (!ifs.read(reinterpret_cast<char*>(buf.data()), size)) {
        std::cerr << "Failed to read ELF: " << path << "\n";
        return false;
    }

    if (buf.size() < sizeof(Elf32_Ehdr)) {
        std::cerr << "ELF too small\n";
        return false;
    }
    const auto* ehdr = reinterpret_cast<const Elf32_Ehdr*>(buf.data());
    if (std::memcmp(ehdr->e_ident, ELFMAG, SELFMAG) != 0 ||
        ehdr->e_ident[EI_CLASS] != ELFCLASS32) {
        std::cerr << "Not a valid ELF32 file\n";
        return false;
    }

    for (uint16_t i = 0; i < ehdr->e_phnum; ++i) {
        const size_t off = ehdr->e_phoff + static_cast<size_t>(i) * ehdr->e_phentsize;
        const auto* ph = reinterpret_cast<const Elf32_Phdr*>(buf.data() + off);
        if (ph->p_type != PT_LOAD || ph->p_memsz == 0) {
            continue;
        }

        uint8_t* dst = nullptr;
        uint32_t dst_off = 0;
        if (ph->p_vaddr >= kImemBase && ph->p_vaddr + ph->p_memsz <= kImemBase + kImemSize) {
            dst = imem.data();
            dst_off = ph->p_vaddr - kImemBase;
        } else if (ph->p_vaddr >= kDmemBase && ph->p_vaddr + ph->p_memsz <= kDmemBase + kDmemSize) {
            dst = dmem.data();
            dst_off = ph->p_vaddr - kDmemBase;
        } else {
            std::cerr << "PT_LOAD out of bounds: vaddr=0x" << std::hex << ph->p_vaddr << std::dec << "\n";
            return false;
        }

        if (ph->p_filesz > 0) {
            std::memcpy(dst + dst_off, buf.data() + ph->p_offset, ph->p_filesz);
        }
        if (ph->p_memsz > ph->p_filesz) {
            std::memset(dst + dst_off + ph->p_filesz, 0, ph->p_memsz - ph->p_filesz);
        }
    }
    return true;
}

inline bool read_word_checked(uint32_t addr,
                              const std::vector<uint8_t>& imem,
                              const std::vector<uint8_t>& dmem,
                              uint32_t& out_val) {
    if (addr >= kDmemBase && (addr - kDmemBase) + 4 <= kDmemSize) {
        out_val = read_u32_le(dmem, addr - kDmemBase);
        return true;
    }
    if (addr + 4 <= kImemSize) {
        out_val = read_u32_le(imem, addr);
        return true;
    }
    return false;
}

inline bool write_word_strb_checked(uint32_t addr,
                                    uint8_t wstrb,
                                    uint32_t wdata,
                                    std::vector<uint8_t>& dmem) {
    if (addr >= kDmemBase && (addr - kDmemBase) + 4 <= kDmemSize) {
        uint32_t off = addr - kDmemBase;
        for (int b = 0; b < 4; ++b) {
            if (wstrb & (1 << b)) {
                dmem[off + b] = static_cast<uint8_t>((wdata >> (8 * b)) & 0xFF);
            }
        }
        return true;
    }
    return false;
}

} // namespace sim_common

#endif // SIM_COMMON_HPP
