#!/bin/bash

# Ghostty Terminal Setup - Test Runner
# Runs tests for all three installation methods
# Supports both Docker and Podman
# Usage: ./run-tests.sh [nix|homebrew|script|config|all]

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOCKER_DIR="$SCRIPT_DIR/docker"

# Detect container runtime (docker or podman)
detect_container_runtime() {
    if command -v podman &> /dev/null; then
        echo "podman"
    elif command -v docker &> /dev/null; then
        echo "docker"
    else
        echo ""
    fi
}

CONTAINER_RUNTIME=$(detect_container_runtime)

# Parse arguments
TEST_TYPE="${1:-all}"

echo -e "${BLUE}=== Ghostty Setup Test Runner ===${NC}"
echo ""

# Check container runtime
if [ -z "$CONTAINER_RUNTIME" ]; then
    echo -e "${YELLOW}Warning: Neither Docker nor Podman is available${NC}"
    echo "Container-based tests will be skipped"
    echo ""
else
    echo -e "${CYAN}Using container runtime: ${CONTAINER_RUNTIME}${NC}"
    echo ""
fi

# Function to run a test
run_test() {
    local test_name="$1"
    local dockerfile="$2"

    echo -e "${CYAN}Running ${test_name} test...${NC}"

    if [ -z "$CONTAINER_RUNTIME" ]; then
        echo -e "${YELLOW}Skipping ${test_name} - no container runtime${NC}"
        return 0
    fi

    # Build the image
    $CONTAINER_RUNTIME build -f "$DOCKER_DIR/$dockerfile" -t "ghostty-test-$test_name" "$SCRIPT_DIR/../" 2>&1

    if [ $? -eq 0 ]; then
        echo -e "${GREEN}✓ ${test_name} test passed${NC}"
    else
        echo -e "${RED}✗ ${test_name} test failed${NC}"
        return 1
    fi
}

# Validate Nix flake syntax (no container needed)
test_nix_syntax() {
    echo -e "${CYAN}Testing Nix flake syntax...${NC}"

    cd "$SCRIPT_DIR/../"

    # Check if nix is available locally
    if command -v nix &> /dev/null; then
        nix-instantiate --parse flake.nix > /dev/null && echo "flake.nix: OK"
        nix-instantiate --parse home/configuration.nix > /dev/null && echo "home/configuration.nix: OK"
        nix-instantiate --parse ghostty/ghostty.nix > /dev/null && echo "ghostty/ghostty.nix: OK"
        nix-instantiate --parse zsh/zshrc.nix > /dev/null && echo "zsh/zshrc.nix: OK"
        echo -e "${GREEN}✓ Nix syntax validation passed${NC}"
    else
        echo -e "${YELLOW}Nix not installed locally - skipping syntax check${NC}"
        echo "(${CONTAINER_RUNTIME:+$CONTAINER_RUNTIME test will still run if available})"
    fi
}

# Test Nix setup
test_nix() {
    echo -e "\n${YELLOW}--- Testing Nix Flakes Setup ---${NC}"
    test_nix_syntax
    run_test "nix" "Dockerfile.nix"
}

# Test Homebrew setup
test_homebrew() {
    echo -e "\n${YELLOW}--- Testing Homebrew Setup ---${NC}"

    # Always try local brew test if available
    if command -v brew &> /dev/null; then
        echo -e "${CYAN}Testing Brewfile locally...${NC}"
        cd "$SCRIPT_DIR/../"
        brew bundle check 2>&1 || echo "Some packages missing (expected)"
    fi

    run_test "homebrew" "Dockerfile.homebrew"
}

# Test shell script setup
test_script() {
    echo -e "\n${YELLOW}--- Testing Shell Script Setup ---${NC}"

    cd "$SCRIPT_DIR/../"

    # Test shell script syntax
    echo -e "${CYAN}Testing script syntax...${NC}"
    bash -n setup.sh && echo "Bash syntax: OK"
    bash -n install.sh && echo "install.sh Bash syntax: OK"
    # Test with zsh if available
    if command -v zsh &> /dev/null; then
        zsh -n setup.sh 2>&1 && echo "Zsh syntax: OK" || true
    fi
    file setup.sh

    run_test "script" "Dockerfile.script"
}

# === Custom Fork Additions ===
# Validate fork-specific config overrides and custom setup wiring (local only,
# no container needed). Skips checks whose tools are not installed.
test_config() {
    echo -e "\n${YELLOW}--- Testing Custom Fork Additions Config ---${NC}"

    cd "$SCRIPT_DIR/../"
    local failures=0

    # ghostty_config: fork marker, upstream value untouched, override last
    echo -e "${CYAN}Testing ghostty_config fork overrides...${NC}"
    if grep -q "Custom Fork Additions" ghostty_config; then
        echo -e "${GREEN}✓${NC} Custom Fork Additions marker present"
    else
        echo -e "${RED}✗${NC} Custom Fork Additions marker missing in ghostty_config"
        failures=$((failures + 1))
    fi
    if grep -q "font-size = 14" ghostty_config && grep -q "font-size = 12" ghostty_config; then
        local last_font_size
        last_font_size="$(grep -E '^\s*font-size\s*=' ghostty_config | tail -1 | tr -d ' ')"
        if [ "$last_font_size" = "font-size=12" ]; then
            echo -e "${GREEN}✓${NC} Last font-size override is 12 (wins over upstream 14)"
        else
            echo -e "${RED}✗${NC} Last font-size line is '$last_font_size', expected 'font-size=12'"
            failures=$((failures + 1))
        fi
    else
        echo -e "${RED}✗${NC} font-size 14/12 values missing in ghostty_config"
        failures=$((failures + 1))
    fi

    # Validate ghostty_config with the real parser if Ghostty is available
    if command -v ghostty &> /dev/null; then
        if ghostty +validate-config --config-file=ghostty_config > /dev/null 2>&1; then
            echo -e "${GREEN}✓${NC} ghostty +validate-config passed"
        else
            echo -e "${RED}✗${NC} ghostty +validate-config failed"
            failures=$((failures + 1))
        fi
    else
        echo -e "${YELLOW}Ghostty not installed - skipping config validation${NC}"
    fi

    # setup.sh / install.sh fork wiring
    echo -e "${CYAN}Testing fork setup wiring...${NC}"
    if grep -q "setup_custom_starship()" setup.sh; then
        echo -e "${GREEN}✓${NC} setup_custom_starship defined in setup.sh"
    else
        echo -e "${RED}✗${NC} setup_custom_starship not defined in setup.sh"
        failures=$((failures + 1))
    fi
    # setup.sh defines it once and calls it in both menu branches (options 1 and 3)
    if [ "$(grep -cE '^[[:space:]]*setup_custom_starship$' setup.sh)" -ge 2 ]; then
        echo -e "${GREEN}✓${NC} setup_custom_starship called in both setup menu paths"
    else
        echo -e "${RED}✗${NC} setup_custom_starship not wired into setup menu paths"
        failures=$((failures + 1))
    fi
    if grep -q "setup_custom_starship" install.sh; then
        echo -e "${GREEN}✓${NC} setup_custom_starship called from install.sh"
    else
        echo -e "${RED}✗${NC} setup_custom_starship not wired into install.sh"
        failures=$((failures + 1))
    fi
    if grep -q "brew trust anomalyco/tap" setup.sh; then
        echo -e "${GREEN}✓${NC} Fork tap trust step present in setup.sh"
    else
        echo -e "${RED}✗${NC} Fork tap trust step missing in setup.sh"
        failures=$((failures + 1))
    fi

    # Starship plain-text-symbols preset renders if starship is available
    if command -v starship &> /dev/null; then
        local tmp_toml
        tmp_toml="$(mktemp)"
        if starship preset plain-text-symbols -o "$tmp_toml" --force > /dev/null 2>&1 && [ -s "$tmp_toml" ]; then
            echo -e "${GREEN}✓${NC} starship plain-text-symbols preset renders"
        else
            echo -e "${RED}✗${NC} starship plain-text-symbols preset failed to render"
            failures=$((failures + 1))
        fi
        rm -f "$tmp_toml"
    else
        echo -e "${YELLOW}Starship not installed - skipping preset check${NC}"
    fi

    if [ "$failures" -gt 0 ]; then
        echo -e "${RED}✗ Fork config test failed ($failures failure(s))${NC}"
        return 1
    fi
    echo -e "${GREEN}✓ Fork config test passed${NC}"
}
# === End Custom Fork Additions ===

# Main
case "$TEST_TYPE" in
    nix)
        test_nix
        ;;
    homebrew)
        test_homebrew
        ;;
    script)
        test_script
        ;;
    config)
        # === Custom Fork Additions ===
        test_config
        # === End Custom Fork Additions ===
        ;;
    all)
        test_nix
        test_homebrew
        test_script
        test_config
        ;;
    *)
        echo "Usage: $0 [nix|homebrew|script|config|all]"
        exit 1
        ;;
esac

echo -e "\n${GREEN}=== Tests Complete ===${NC}"
