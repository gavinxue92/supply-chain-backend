FROM maven:3.9.9-eclipse-temurin-21 AS build
WORKDIR /workspace
# 境内构建走阿里云 Maven 镜像：Maven Central 直连实测约 35kB/s，镜像快 10 倍以上
RUN mkdir -p /root/.m2 && printf '%s\n' '<settings><mirrors><mirror><id>aliyun</id><mirrorOf>central</mirrorOf><url>https://maven.aliyun.com/repository/public</url></mirror></mirrors></settings>' > /root/.m2/settings.xml
COPY pom.xml .
COPY src ./src
RUN mvn -B -DskipTests package

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /workspace/target/supply-chain-backend-0.1.0-SNAPSHOT.jar /app/app.jar
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
