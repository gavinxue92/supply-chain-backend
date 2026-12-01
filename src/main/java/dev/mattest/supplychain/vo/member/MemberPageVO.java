package dev.mattest.supplychain.vo.member;

import java.util.List;

public record MemberPageVO(
        List<MemberVO> items,
        long total,
        int page,
        int pageSize) {
}
