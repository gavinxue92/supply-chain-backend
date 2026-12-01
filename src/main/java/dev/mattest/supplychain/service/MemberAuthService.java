package dev.mattest.supplychain.service;

import dev.mattest.supplychain.dto.member.MemberLoginRequest;
import dev.mattest.supplychain.dto.member.MemberRegisterRequest;
import dev.mattest.supplychain.security.MemberPrincipal;
import dev.mattest.supplychain.vo.member.MemberVO;

public interface MemberAuthService {
    MemberVO register(MemberRegisterRequest request);

    LoginSession login(MemberLoginRequest request);

    void logout(long sessionId);

    MemberPrincipal authenticateSession(String token);

    MemberVO currentMember(long memberId);

    record LoginSession(MemberVO response, String token) {
    }
}
