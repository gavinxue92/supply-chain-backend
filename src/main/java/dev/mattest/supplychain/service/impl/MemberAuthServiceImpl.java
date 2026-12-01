package dev.mattest.supplychain.service.impl;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import dev.mattest.supplychain.dto.member.MemberLoginRequest;
import dev.mattest.supplychain.dto.member.MemberRegisterRequest;
import dev.mattest.supplychain.entity.Member;
import dev.mattest.supplychain.entity.MemberSession;
import dev.mattest.supplychain.mapper.MemberMapper;
import dev.mattest.supplychain.mapper.MemberSessionMapper;
import dev.mattest.supplychain.security.MemberPrincipal;
import dev.mattest.supplychain.security.SessionTokenHasher;
import dev.mattest.supplychain.service.MemberAuthService;
import dev.mattest.supplychain.vo.member.MemberVO;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.security.SecureRandom;
import java.time.Clock;
import java.time.Duration;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.Base64;

@Service
public class MemberAuthServiceImpl implements MemberAuthService {
    private final MemberMapper memberMapper;
    private final MemberSessionMapper sessionMapper;
    private final PasswordEncoder passwordEncoder;
    private final Clock clock;
    private final Duration sessionTtl;
    private final SecureRandom secureRandom = new SecureRandom();

    public MemberAuthServiceImpl(
            MemberMapper memberMapper,
            MemberSessionMapper sessionMapper,
            PasswordEncoder passwordEncoder,
            Clock clock,
            @Value("${app.member.session-ttl:P7D}") Duration sessionTtl) {
        this.memberMapper = memberMapper;
        this.sessionMapper = sessionMapper;
        this.passwordEncoder = passwordEncoder;
        this.clock = clock;
        this.sessionTtl = sessionTtl;
    }

    @Override
    @Transactional
    public MemberVO register(MemberRegisterRequest request) {
        if (!request.password().equals(request.confirmPassword())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "两次输入的密码不一致");
        }
        if (memberMapper.selectOne(new LambdaQueryWrapper<Member>()
                .eq(Member::getPhone, request.phone())) != null) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "该手机号已注册，请直接登录");
        }

        LocalDateTime now = now();
        Member member = new Member();
        member.setPhone(request.phone());
        member.setPasswordHash(passwordEncoder.encode(request.password()));
        member.setIsActive(true);
        member.setRegisteredAt(now);
        memberMapper.insert(member);
        return toVO(member);
    }

    @Override
    @Transactional
    public LoginSession login(MemberLoginRequest request) {
        Member member = memberMapper.selectOne(new LambdaQueryWrapper<Member>()
                .eq(Member::getPhone, request.phone()));
        if (member == null) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "该手机号未注册，请先注册");
        }
        if (!Boolean.TRUE.equals(member.getIsActive())) {
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "账号已停用，请联系客服");
        }
        if (!passwordEncoder.matches(request.password(), member.getPasswordHash())) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "手机号或密码错误");
        }

        LocalDateTime now = now();
        memberMapper.update(null, new LambdaUpdateWrapper<Member>()
                .eq(Member::getId, member.getId())
                .set(Member::getLastLoginAt, now));
        member.setLastLoginAt(now);

        byte[] tokenBytes = new byte[32];
        secureRandom.nextBytes(tokenBytes);
        String token = Base64.getUrlEncoder().withoutPadding().encodeToString(tokenBytes);

        MemberSession session = new MemberSession();
        session.setMemberId(member.getId());
        session.setSessionTokenHash(SessionTokenHasher.hash(token));
        session.setLastActivityAt(now);
        session.setExpiresAt(now.plus(sessionTtl));
        sessionMapper.insert(session);

        return new LoginSession(toVO(member), token);
    }

    @Override
    @Transactional
    public void logout(long sessionId) {
        sessionMapper.deleteById(sessionId);
    }

    @Override
    public MemberPrincipal authenticateSession(String token) {
        LocalDateTime now = now();
        MemberSession session = sessionMapper.selectOne(new LambdaQueryWrapper<MemberSession>()
                .eq(MemberSession::getSessionTokenHash, SessionTokenHasher.hash(token))
                .gt(MemberSession::getExpiresAt, now));
        if (session == null) {
            return null;
        }
        Member member = memberMapper.selectById(session.getMemberId());
        if (member == null || !Boolean.TRUE.equals(member.getIsActive())) {
            return null;
        }
        return new MemberPrincipal(member.getId(), member.getPhone(), session.getId());
    }

    @Override
    public MemberVO currentMember(long memberId) {
        Member member = memberMapper.selectById(memberId);
        if (member == null) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "Authentication required");
        }
        return toVO(member);
    }

    private MemberVO toVO(Member member) {
        return new MemberVO(
                member.getId(),
                member.getPhone(),
                member.getIsActive(),
                member.getRegisteredAt(),
                member.getLastLoginAt());
    }

    private LocalDateTime now() {
        return LocalDateTime.ofInstant(clock.instant(), ZoneOffset.UTC);
    }
}
