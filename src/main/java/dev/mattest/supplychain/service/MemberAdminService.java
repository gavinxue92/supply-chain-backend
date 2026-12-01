package dev.mattest.supplychain.service;

import dev.mattest.supplychain.security.AdminPrincipal;
import dev.mattest.supplychain.vo.member.MemberPageVO;

public interface MemberAdminService {
    MemberPageVO list(int page, int pageSize, String phone);

    void setActive(AdminPrincipal actor, long memberId, boolean active);
}
