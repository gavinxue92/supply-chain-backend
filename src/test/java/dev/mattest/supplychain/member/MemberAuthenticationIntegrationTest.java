package dev.mattest.supplychain.member;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.http.HttpEntity;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.jdbc.Sql;
import org.testcontainers.containers.MySQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;

import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

@Testcontainers
@Sql("/admin-test-seed.sql")
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
class MemberAuthenticationIntegrationTest {
    @Container
    private static final MySQLContainer<?> MYSQL =
            new MySQLContainer<>("mysql:8.0")
                    .withDatabaseName("supply_chain")
                    .withUsername("test")
                    .withPassword("test");

    @DynamicPropertySource
    static void databaseProperties(DynamicPropertyRegistry registry) {
        registry.add("spring.datasource.url", MYSQL::getJdbcUrl);
        registry.add("spring.datasource.username", MYSQL::getUsername);
        registry.add("spring.datasource.password", MYSQL::getPassword);
        registry.add("app.security.allowed-origins", () -> "http://localhost:5173");
        registry.add("app.security.cookie-secure", () -> "false");
        registry.add("app.security.login-rate-limit.max-attempts", () -> "100");
    }

    @LocalServerPort
    private int port;

    @Autowired
    private TestRestTemplate rest;

    @Test
    void registerValidatesPhoneAndRejectsDuplicates() {
        ResponseEntity<Map<String, Object>> invalidPhone = post(
                "/api/v1/members/register",
                Map.of("phone", "12345", "password", "123456", "confirmPassword", "123456"));
        assertThat(invalidPhone.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);

        ResponseEntity<Map<String, Object>> mismatched = post(
                "/api/v1/members/register",
                Map.of("phone", "13800001111", "password", "123456", "confirmPassword", "654321"));
        assertThat(mismatched.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);

        ResponseEntity<Map<String, Object>> registered = post(
                "/api/v1/members/register",
                Map.of("phone", "13800001111", "password", "123456", "confirmPassword", "123456"));
        assertThat(registered.getStatusCode()).isEqualTo(HttpStatus.CREATED);
        assertThat(registered.getBody()).containsEntry("success", true);

        ResponseEntity<Map<String, Object>> duplicate = post(
                "/api/v1/members/register",
                Map.of("phone", "13800001111", "password", "123456", "confirmPassword", "123456"));
        assertThat(duplicate.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
        assertThat(duplicate.getBody().get("message").toString()).contains("已注册");
    }

    @Test
    void loginSetsSessionAndLogoutRevokesIt() {
        post("/api/v1/members/register", Map.of(
                "phone", "13800002222", "password", "123456", "confirmPassword", "123456"));

        ResponseEntity<String> anonymous = rest.getForEntity(url("/api/v1/members/me"), String.class);
        assertThat(anonymous.getStatusCode()).isEqualTo(HttpStatus.UNAUTHORIZED);

        ResponseEntity<Map<String, Object>> unregistered = post(
                "/api/v1/members/login", Map.of("phone", "13900002222", "password", "123456"));
        assertThat(unregistered.getStatusCode()).isEqualTo(HttpStatus.UNAUTHORIZED);
        assertThat(unregistered.getBody().get("message").toString()).contains("未注册");

        ResponseEntity<Map<String, Object>> wrongPassword = post(
                "/api/v1/members/login", Map.of("phone", "13800002222", "password", "999999"));
        assertThat(wrongPassword.getStatusCode()).isEqualTo(HttpStatus.UNAUTHORIZED);

        ResponseEntity<Map<String, Object>> login = post(
                "/api/v1/members/login", Map.of("phone", "13800002222", "password", "123456"));
        assertThat(login.getStatusCode()).isEqualTo(HttpStatus.OK);
        String memberCookie = cookieValue(login.getHeaders(), "MEMBER_SESSION");
        assertThat(memberCookie).isNotBlank();

        ResponseEntity<Map<String, Object>> me = rest.exchange(
                url("/api/v1/members/me"),
                HttpMethod.GET,
                new HttpEntity<>(memberHeaders(memberCookie)),
                new ParameterizedTypeReference<>() {});
        assertThat(me.getStatusCode()).isEqualTo(HttpStatus.OK);
        @SuppressWarnings("unchecked")
        Map<String, Object> data = (Map<String, Object>) me.getBody().get("data");
        assertThat(data).containsEntry("phone", "13800002222");

        ResponseEntity<String> logout = rest.exchange(
                url("/api/v1/members/logout"),
                HttpMethod.POST,
                new HttpEntity<>(memberHeaders(memberCookie)),
                String.class);
        assertThat(logout.getStatusCode()).isEqualTo(HttpStatus.OK);

        ResponseEntity<String> revoked = rest.exchange(
                url("/api/v1/members/me"),
                HttpMethod.GET,
                new HttpEntity<>(memberHeaders(memberCookie)),
                String.class);
        assertThat(revoked.getStatusCode()).isEqualTo(HttpStatus.UNAUTHORIZED);
    }

    @Test
    void adminCanSearchAndDisableMembers() {
        post("/api/v1/members/register", Map.of(
                "phone", "13800003333", "password", "123456", "confirmPassword", "123456"));

        HttpHeaders adminHeaders = adminHeaders();
        ResponseEntity<Map<String, Object>> list = rest.exchange(
                url("/api/v1/admin/members?page=1&pageSize=20"),
                HttpMethod.GET,
                new HttpEntity<>(adminHeaders),
                new ParameterizedTypeReference<>() {});
        assertThat(list.getStatusCode()).isEqualTo(HttpStatus.OK);
        @SuppressWarnings("unchecked")
        Map<String, Object> pageData = (Map<String, Object>) list.getBody().get("data");
        assertThat(pageData).containsEntry("total", 1L);

        ResponseEntity<Map<String, Object>> searched = rest.exchange(
                url("/api/v1/admin/members?page=1&pageSize=20&phone=13800003333"),
                HttpMethod.GET,
                new HttpEntity<>(adminHeaders),
                new ParameterizedTypeReference<>() {});
        assertThat(searched.getStatusCode()).isEqualTo(HttpStatus.OK);

        ResponseEntity<String> disable = rest.exchange(
                url("/api/v1/admin/members/1/active"),
                HttpMethod.PATCH,
                new HttpEntity<>(Map.of("active", false), adminHeaders),
                String.class);
        assertThat(disable.getStatusCode()).isEqualTo(HttpStatus.OK);

        ResponseEntity<Map<String, Object>> disabledLogin = post(
                "/api/v1/members/login", Map.of("phone", "13800003333", "password", "123456"));
        assertThat(disabledLogin.getStatusCode()).isEqualTo(HttpStatus.FORBIDDEN);
    }

    private HttpHeaders adminHeaders() {
        ResponseEntity<Map<String, Object>> csrfResponse = rest.exchange(
                url("/api/v1/admin/auth/csrf"),
                HttpMethod.GET,
                HttpEntity.EMPTY,
                new ParameterizedTypeReference<>() {});
        String csrfCookie = cookieValue(csrfResponse.getHeaders(), "XSRF-TOKEN");
        @SuppressWarnings("unchecked")
        Map<String, Object> csrfData = (Map<String, Object>) csrfResponse.getBody().get("data");
        String csrfToken = (String) csrfData.get("token");

        HttpHeaders headers = new HttpHeaders();
        headers.add(HttpHeaders.COOKIE, csrfCookie);
        headers.add("X-XSRF-TOKEN", csrfToken);
        headers.setContentType(MediaType.APPLICATION_JSON);

        ResponseEntity<Map<String, Object>> login = rest.exchange(
                url("/api/v1/admin/auth/login"),
                HttpMethod.POST,
                new HttpEntity<>(Map.of("username", "root-admin",
                        "password", "A-strong-test-password-123!"), headers),
                new ParameterizedTypeReference<>() {});
        assertThat(login.getStatusCode()).isEqualTo(HttpStatus.OK);
        String adminCookie = cookieValue(login.getHeaders(), "ADMIN_SESSION");

        HttpHeaders authenticated = new HttpHeaders();
        authenticated.add(HttpHeaders.COOKIE, adminCookie + "; " + csrfCookie);
        authenticated.add("X-XSRF-TOKEN", csrfToken);
        authenticated.setContentType(MediaType.APPLICATION_JSON);
        return authenticated;
    }

    private HttpHeaders memberHeaders(String memberCookie) {
        HttpHeaders headers = new HttpHeaders();
        headers.add(HttpHeaders.COOKIE, memberCookie);
        headers.setContentType(MediaType.APPLICATION_JSON);
        return headers;
    }

    private ResponseEntity<Map<String, Object>> post(String path, Object body) {
        return rest.exchange(
                url(path), HttpMethod.POST,
                new HttpEntity<>(body, jsonHeaders()),
                new ParameterizedTypeReference<>() {});
    }

    private HttpHeaders jsonHeaders() {
        HttpHeaders headers = new HttpHeaders();
        headers.setContentType(MediaType.APPLICATION_JSON);
        return headers;
    }

    private String cookieValue(HttpHeaders headers, String name) {
        return headers.get(HttpHeaders.SET_COOKIE).stream()
                .filter(cookie -> cookie.startsWith(name + "="))
                .map(cookie -> cookie.split(";", 2)[0])
                .findFirst()
                .orElse("");
    }

    private String url(String path) {
        return "http://localhost:" + port + path;
    }
}
