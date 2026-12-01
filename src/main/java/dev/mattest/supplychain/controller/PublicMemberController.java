package dev.mattest.supplychain.controller;

import dev.mattest.supplychain.common.Result;
import dev.mattest.supplychain.dto.member.MemberLoginRequest;
import dev.mattest.supplychain.dto.member.MemberRegisterRequest;
import dev.mattest.supplychain.security.MemberPrincipal;
import dev.mattest.supplychain.security.MemberSessionFilter;
import dev.mattest.supplychain.service.MemberAuthService;
import dev.mattest.supplychain.vo.member.MemberVO;
import io.swagger.v3.oas.annotations.security.SecurityRequirement;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.validation.Valid;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseCookie;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

import java.time.Duration;

@RestController
@RequestMapping("/api/v1/members")
public class PublicMemberController {
    private final MemberAuthService memberAuthService;
    private final boolean cookieSecure;
    private final Duration sessionTtl;

    public PublicMemberController(
            MemberAuthService memberAuthService,
            @Value("${app.security.cookie-secure:true}") boolean cookieSecure,
            @Value("${app.member.session-ttl:P7D}") Duration sessionTtl) {
        this.memberAuthService = memberAuthService;
        this.cookieSecure = cookieSecure;
        this.sessionTtl = sessionTtl;
    }

    @PostMapping("/register")
    @ResponseStatus(HttpStatus.CREATED)
    public Result<MemberVO> register(@Valid @RequestBody MemberRegisterRequest request) {
        return Result.success(memberAuthService.register(request));
    }

    @PostMapping("/login")
    public Result<MemberVO> login(
            @Valid @RequestBody MemberLoginRequest request,
            HttpServletResponse response) {
        MemberAuthService.LoginSession login = memberAuthService.login(request);
        response.addHeader("Set-Cookie", sessionCookie(login.token(), sessionTtl).toString());
        return Result.success(login.response());
    }

    @GetMapping("/me")
    @SecurityRequirement(name = "memberSession")
    public Result<MemberVO> currentMember(@AuthenticationPrincipal MemberPrincipal principal) {
        return Result.success(memberAuthService.currentMember(principal.memberId()));
    }

    @PostMapping("/logout")
    @SecurityRequirement(name = "memberSession")
    public Result<Void> logout(
            @AuthenticationPrincipal MemberPrincipal principal,
            HttpServletResponse response) {
        memberAuthService.logout(principal.sessionId());
        response.addHeader("Set-Cookie", sessionCookie("", Duration.ZERO).toString());
        return Result.success(null);
    }

    private ResponseCookie sessionCookie(String value, Duration maxAge) {
        return ResponseCookie.from(MemberSessionFilter.COOKIE_NAME, value)
                .httpOnly(true)
                .secure(cookieSecure)
                .sameSite("Lax")
                .path("/api/v1")
                .maxAge(maxAge)
                .build();
    }
}
