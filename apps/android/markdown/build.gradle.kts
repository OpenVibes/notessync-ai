import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
        allWarningsAsErrors.set(false)
    }
}

val copyMarkdownFixtures by tasks.registering(Sync::class) {
    from(rootProject.file("../../docs/fixtures/markdown")) {
        include("*.md")
        exclude("README.md")
    }
    into(layout.buildDirectory.dir("generated/fixtures-res/fixtures/markdown"))
}

sourceSets {
    test {
        resources.srcDir(layout.buildDirectory.dir("generated/fixtures-res"))
    }
}

tasks.named("processTestResources") {
    dependsOn(copyMarkdownFixtures)
}

dependencies {
    testImplementation(libs.junit)
}
