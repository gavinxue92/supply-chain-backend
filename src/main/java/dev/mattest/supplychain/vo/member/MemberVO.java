package dev.mattest.supplychain.vo.member;

import java.time.LocalDateTime;

public record MemberVO(
        Long id,
        String phone,
        Boolean active,
        LocalDateTime registeredAt,
        LocalDateTime lastLoginAt) {
}
