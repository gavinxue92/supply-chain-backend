package dev.mattest.supplychain.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import dev.mattest.supplychain.entity.Member;
import dev.mattest.supplychain.entity.MemberSession;
import dev.mattest.supplychain.mapper.MemberMapper;
import dev.mattest.supplychain.mapper.MemberSessionMapper;
import dev.mattest.supplychain.security.AdminPrincipal;
import dev.mattest.supplychain.service.MemberAdminService;
import dev.mattest.supplychain.service.impl.AuditLogWriter;
import dev.mattest.supplychain.vo.member.MemberPageVO;
import dev.mattest.supplychain.vo.member.MemberVO;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;
import java.util.Map;

@Service
public class MemberAdminServiceImpl implements MemberAdminService {
    private static final int MAX_PAGE_SIZE = 50;

    private final MemberMapper memberMapper;
    private final MemberSessionMapper sessionMapper;
    private final AuditLogWriter auditLogWriter;

    public MemberAdminServiceImpl(
            MemberMapper memberMapper,
            MemberSessionMapper sessionMapper,
            AuditLogWriter auditLogWriter) {
        this.memberMapper = memberMapper;
        this.sessionMapper = sessionMapper;
        this.auditLogWriter = auditLogWriter;
    }

    @Override
    public MemberPageVO list(int page, int pageSize, String phone) {
        int safePage = Math.max(page, 1);
        int safePageSize = Math.min(Math.max(pageSize, 1), MAX_PAGE_SIZE);

        LambdaQueryWrapper<Member> query = new LambdaQueryWrapper<Member>();
        if (phone != null && !phone.isBlank()) {
            query.like(Member::getPhone, phone.trim());
        }
        query.orderByAsc(Member::getId);
        List<Member> all = memberMapper.selectList(query);
        long total = all.size();
        int from = Math.toIntExact((long) (safePage - 1) * safePageSize);
        if (from >= all.size()) {
            return new MemberPageVO(List.of(), total, safePage, safePageSize);
        }
        int to = Math.min(from + safePageSize, all.size());
        List<MemberVO> items = all.subList(from, to).stream()
                .map(member -> new MemberVO(
                        member.getId(),
                        member.getPhone(),
                        member.getIsActive(),
                        member.getRegisteredAt(),
                        member.getLastLoginAt()))
                .toList();
        return new MemberPageVO(items, total, safePage, safePageSize);
    }

    @Override
    @Transactional
    public void setActive(AdminPrincipal actor, long memberId, boolean active) {
        Member member = memberMapper.selectById(memberId);
        if (member == null) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Member not found");
        }
        memberMapper.update(null, new LambdaUpdateWrapper<Member>()
                .eq(Member::getId, memberId)
                .set(Member::getIsActive, active));
        if (!active) {
            sessionMapper.delete(new LambdaQueryWrapper<MemberSession>()
                    .eq(MemberSession::getMemberId, memberId));
        }
        auditLogWriter.write(actor.id(), active ? "MEMBER_ENABLED" : "MEMBER_DISABLED",
                "members", memberId, Map.of("phone", member.getPhone()));
    }
}
