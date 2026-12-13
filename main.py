"""
BLACKOUT: The Underground Table
A single-player blackjack game against the house.

This file is the starting point of the game. When you launch Blackout,
this is the file that runs. For now it contains the welcome screen:
a smoky, dimly lit room with a Start Game, Settings and Exit button.
"""

import math
import os
import random
import sys

import pygame

# ---------------------------------------------------------------------------
# Basic settings
# ---------------------------------------------------------------------------
WIDTH, HEIGHT = 1280, 720
FPS = 60

GOLD = (212, 175, 90)
GOLD_BRIGHT = (255, 225, 150)
GOLD_DIM = (120, 98, 52)
CREAM = (236, 226, 204)

# Things the player can change in the Settings screen.
settings = {"smoke": True, "flicker": True}


def clamp(value, low=0.0, high=1.0):
    return max(low, min(high, value))


def smoothstep(edge0, edge1, x):
    """Gentle 0 -> 1 transition. Used to make soft edges on light and shadow."""
    t = clamp((x - edge0) / (edge1 - edge0))
    return t * t * (3 - 2 * t)


# ---------------------------------------------------------------------------
# Fonts
# ---------------------------------------------------------------------------
def load_font(size, bold=False):
    return pygame.font.SysFont("georgia,palatinolinotype,timesnewroman,serif", size, bold=bold)


# ---------------------------------------------------------------------------
# The room: wall, table, cards and chips (drawn once, reused every frame)
# ---------------------------------------------------------------------------
def draw_heart(surf, cx, cy, s, color):
    pygame.draw.circle(surf, color, (cx - s // 2, cy - s // 4), s // 2)
    pygame.draw.circle(surf, color, (cx + s // 2, cy - s // 4), s // 2)
    pygame.draw.polygon(surf, color, [(cx - s, cy - s // 8), (cx + s, cy - s // 8), (cx, cy + s)])


def draw_spade(surf, cx, cy, s, color):
    pygame.draw.circle(surf, color, (cx - s // 2, cy + s // 6), s // 2)
    pygame.draw.circle(surf, color, (cx + s // 2, cy + s // 6), s // 2)
    pygame.draw.polygon(surf, color, [(cx - s, cy + s // 8), (cx + s, cy + s // 8), (cx, cy - s)])
    pygame.draw.polygon(surf, color, [(cx, cy), (cx - s // 3, cy + s), (cx + s // 3, cy + s)])


def make_card(rank, suit, font):
    card = pygame.Surface((110, 154), pygame.SRCALPHA)
    pygame.draw.rect(card, (232, 224, 204), card.get_rect(), border_radius=9)
    pygame.draw.rect(card, (90, 70, 50), card.get_rect(), width=2, border_radius=9)
    color = (150, 25, 30) if suit == "heart" else (25, 22, 22)
    text = font.render(rank, True, color)
    card.blit(text, (10, 6))
    if suit == "heart":
        draw_heart(card, 55, 85, 22, color)
    else:
        draw_spade(card, 55, 82, 22, color)
    return card


def draw_chip_stack(surf, x, y, count, color):
    for i in range(count):
        cy = y - i * 9
        pygame.draw.ellipse(surf, tuple(int(c * 0.55) for c in color), (x - 34, cy, 68, 24))
        pygame.draw.ellipse(surf, color, (x - 34, cy - 6, 68, 24))
        pygame.draw.ellipse(surf, (235, 225, 205), (x - 34, cy - 6, 68, 24), width=2)
        pygame.draw.ellipse(surf, tuple(int(c * 0.75) for c in color), (x - 20, cy - 1, 40, 14), width=2)


def build_room():
    """Paint the static background: a dark brick-like wall and a card table."""
    rng = random.Random(7)
    room = pygame.Surface((WIDTH, HEIGHT))

    # Wall: dark vertical gradient
    for y in range(HEIGHT):
        t = y / HEIGHT
        room.fill((int(26 + 14 * t), int(20 + 10 * t), int(17 + 8 * t)), (0, y, WIDTH, 1))

    # Wall texture: faint rough bricks
    brick_w, brick_h = 120, 40
    for row in range(HEIGHT // brick_h):
        offset = (row % 2) * (brick_w // 2)
        for col in range(-1, WIDTH // brick_w + 2):
            shade = rng.randint(-8, 10)
            r = (col * brick_w + offset + 3, row * brick_h + 3, brick_w - 6, brick_h - 6)
            base = room.get_at((min(WIDTH - 1, max(0, r[0])), min(HEIGHT - 1, r[1])))[:3]
            color = tuple(clamp(c + shade, 0, 255) for c in base)
            pygame.draw.rect(room, tuple(int(c) for c in color), r, border_radius=3)

    # Table edge and felt
    pygame.draw.rect(room, (34, 22, 15), (0, 540, WIDTH, HEIGHT - 540))
    for y in range(540, HEIGHT):
        t = (y - 540) / (HEIGHT - 540)
        room.fill((int(44 - 14 * t), int(28 - 9 * t), int(19 - 6 * t)), (0, y, WIDTH, 1))
    felt = pygame.Rect(0, 0, 1020, 190)
    felt.center = (WIDTH // 2, 640)
    pygame.draw.ellipse(room, (58, 38, 24), felt.inflate(36, 24))
    pygame.draw.ellipse(room, (16, 78, 56), felt)
    pygame.draw.ellipse(room, GOLD_DIM, felt.inflate(-60, -34), width=2)

    # Cards and chips resting on the felt
    cfont = load_font(34, bold=True)
    for rank, suit, pos, angle in [("A", "spade", (450, 612), 14), ("K", "heart", (505, 622), -6)]:
        card = pygame.transform.rotate(make_card(rank, suit, cfont), angle)
        room.blit(card, card.get_rect(center=pos))
    draw_chip_stack(room, 800, 665, 5, (150, 30, 35))
    draw_chip_stack(room, 870, 650, 3, (30, 30, 36))
    draw_chip_stack(room, 835, 690, 4, (205, 170, 85))

    # Hanging lamp cord and shade at the top
    pygame.draw.line(room, (10, 8, 7), (WIDTH // 2, 0), (WIDTH // 2, 28), 3)
    pygame.draw.polygon(room, (14, 11, 9), [(WIDTH // 2 - 46, 52), (WIDTH // 2 + 46, 52),
                                             (WIDTH // 2 + 14, 24), (WIDTH // 2 - 14, 24)])
    return room


# ---------------------------------------------------------------------------
# Lighting: one lamp above the table. Everything else falls into shadow.
# This high-contrast light-and-dark look is called "chiaroscuro".
# ---------------------------------------------------------------------------
def build_lighting():
    """
    Work out how bright every spot on the screen is, using a small picture
    (160 x 90) and then stretching it up. That is much faster than doing the
    math for every pixel, and the stretching makes the edges nice and soft.
    """
    sw, sh = 160, 90
    darkness = pygame.Surface((sw, sh), pygame.SRCALPHA)
    glow = pygame.Surface((sw, sh))
    for py in range(sh):
        for px in range(sw):
            u = px / sw * 16.0          # 0..16 across
            v = py / sh * 9.0           # 0..9 down
            dx = u - 8.0
            dy = v + 0.5                # distance below the lamp
            spread = abs(dx) / dy
            cone = 1.0 - smoothstep(0.30, 0.78, spread)
            falloff = 1.0 / (1.0 + 0.045 * dy * dy)
            pool_d = math.hypot(dx / 4.8, (v - 6.9) / 1.6)
            pool = 1.0 - smoothstep(0.25, 1.0, pool_d)
            light = clamp(cone * falloff * 0.8 + pool * 0.85)
            ambient = 0.05
            brightness = clamp(ambient + light * (1 - ambient))
            darkness.set_at((px, py), (2, 1, 1, int(255 * (1 - brightness))))
            glow.set_at((px, py), (int(255 * light * 0.28), int(165 * light * 0.28), int(70 * light * 0.28)))
    darkness = pygame.transform.smoothscale(darkness, (WIDTH, HEIGHT))
    glow = pygame.transform.smoothscale(glow, (WIDTH, HEIGHT))
    return darkness, glow


# ---------------------------------------------------------------------------
# Smoke
# ---------------------------------------------------------------------------
def make_smoke_sprite(seed):
    """A soft, irregular cloud. Several fuzzy blobs are stacked together."""
    rng = random.Random(seed)
    size = 64
    base = pygame.Surface((size, size), pygame.SRCALPHA)
    for _ in range(7):
        cx = size / 2 + rng.uniform(-11, 11)
        cy = size / 2 + rng.uniform(-11, 11)
        radius = rng.uniform(11, 21)
        for y in range(size):
            for x in range(size):
                d = math.hypot(x - cx, y - cy) / radius
                if d < 1:
                    add = int(46 * (1 - d) ** 1.6)
                    r, g, b, a = base.get_at((x, y))
                    base.set_at((x, y), (200, 188, 172, min(255, a + add)))
    return pygame.transform.smoothscale(base, (256, 256))


class SmokeParticle:
    def __init__(self, sprites, initial=False):
        self.sprites = sprites
        self.reset(initial)

    def reset(self, initial=False):
        self.sprite = random.choice(self.sprites)
        self.x = random.uniform(-100, WIDTH + 100)
        self.y = random.uniform(0, HEIGHT) if initial else HEIGHT + random.uniform(20, 160)
        self.vx = random.uniform(-9, 9)
        self.vy = random.uniform(-22, -9)
        self.scale = random.uniform(0.8, 1.6)
        self.growth = random.uniform(0.02, 0.06)
        self.angle = random.uniform(0, 360)
        self.spin = random.uniform(-4, 4)
        self.max_alpha = random.uniform(130, 230)
        self.age = random.uniform(0, 20) if initial else 0.0
        self.life = random.uniform(18, 30)
        self.phase = random.uniform(0, 6.28)

    def update(self, dt):
        self.age += dt
        self.x += (self.vx + math.sin(self.age * 0.5 + self.phase) * 10) * dt
        self.y += self.vy * dt
        self.scale += self.growth * dt
        self.angle += self.spin * dt
        if self.age > self.life:
            self.reset()

    def draw(self, surf):
        t = self.age / self.life
        fade = math.sin(clamp(t) * math.pi)          # fade in, then fade out
        alpha = int(self.max_alpha * fade)
        if alpha < 2:
            return
        img = pygame.transform.rotozoom(self.sprite, self.angle, self.scale)
        img.set_alpha(alpha)
        surf.blit(img, img.get_rect(center=(self.x, self.y)))


class Dust:
    """Tiny specks floating in the lamplight."""
    def __init__(self):
        self.reset()

    def reset(self):
        self.x = random.uniform(380, 900)
        self.y = random.uniform(80, 620)
        self.vx = random.uniform(-6, 6)
        self.vy = random.uniform(-8, 3)
        self.size = random.choice([1, 1, 2])
        self.phase = random.uniform(0, 6.28)

    def update(self, dt, t):
        self.x += (self.vx + math.sin(t * 0.7 + self.phase) * 4) * dt
        self.y += self.vy * dt
        if self.y < 40 or self.x < 300 or self.x > 980:
            self.reset()
            self.y = random.uniform(400, 640)

    def draw(self, surf, t):
        a = int(60 + 60 * math.sin(t * 1.3 + self.phase))
        dot = pygame.Surface((4, 4), pygame.SRCALPHA)
        pygame.draw.circle(dot, (255, 215, 150, max(10, a)), (2, 2), self.size)
        surf.blit(dot, (self.x, self.y))


# ---------------------------------------------------------------------------
# Buttons
# ---------------------------------------------------------------------------
class Button:
    def __init__(self, label, center, size=(360, 60)):
        self.label = label
        self.rect = pygame.Rect(0, 0, *size)
        self.rect.center = center
        self.hover = 0.0   # 0 = idle, 1 = fully highlighted (animated)
        self.font = load_font(26, bold=True)

    def is_over(self, pos):
        return self.rect.collidepoint(pos)

    def update(self, mouse_pos, dt):
        target = 1.0 if self.is_over(mouse_pos) else 0.0
        self.hover += (target - self.hover) * min(1.0, dt * 12)

    def draw(self, surf):
        h = self.hover
        panel = pygame.Surface(self.rect.size, pygame.SRCALPHA)
        panel.fill((int(12 + 30 * h), int(9 + 20 * h), int(7 + 8 * h), int(190 + 30 * h)))
        surf.blit(panel, self.rect)
        border = tuple(int(GOLD_DIM[i] + (GOLD_BRIGHT[i] - GOLD_DIM[i]) * h) for i in range(3))
        pygame.draw.rect(surf, border, self.rect, width=2, border_radius=4)
        if h > 0.02:
            glow = pygame.Surface((self.rect.w + 60, self.rect.h + 60), pygame.SRCALPHA)
            pygame.draw.rect(glow, (255, 190, 90, int(40 * h)), glow.get_rect().inflate(-20, -20), border_radius=14)
            glow = pygame.transform.smoothscale(
                pygame.transform.smoothscale(glow, (glow.get_width() // 6, glow.get_height() // 6)), glow.get_size())
            surf.blit(glow, glow.get_rect(center=self.rect.center), special_flags=pygame.BLEND_RGBA_ADD)
        color = tuple(int(GOLD[i] + (CREAM[i] - GOLD[i]) * h) for i in range(3))
        text = spaced_text(self.font, self.label.upper(), color, 4)
        surf.blit(text, text.get_rect(center=self.rect.center))


def spaced_text(font, text, color, spacing):
    """Render text with extra space between letters (looks more elegant)."""
    glyphs = [font.render(ch, True, color) for ch in text]
    total = sum(g.get_width() for g in glyphs) + spacing * (len(glyphs) - 1)
    height = max(g.get_height() for g in glyphs)
    out = pygame.Surface((total, height), pygame.SRCALPHA)
    x = 0
    for g in glyphs:
        out.blit(g, (x, 0))
        x += g.get_width() + spacing
    return out


def make_glow(img, strength=1.0):
    """A blurred copy of an image, used to make text look like it is glowing."""
    pad = 40
    # Paint the text onto plain black, blur it, then tint it warm gold.
    # The glow is added to the screen, and adding black changes nothing,
    # so no visible box appears around it.
    base = pygame.Surface((img.get_width() + pad * 2, img.get_height() + pad * 2))
    base.fill((0, 0, 0))
    base.blit(img, (pad, pad))
    small = pygame.transform.smoothscale(base, (base.get_width() // 10, base.get_height() // 10))
    big = pygame.transform.smoothscale(small, base.get_size())
    k = 0.9 * strength
    big.fill((int(255 * k), int(170 * k), int(70 * k)), special_flags=pygame.BLEND_RGB_MULT)
    return big


# ---------------------------------------------------------------------------
# The game itself
# ---------------------------------------------------------------------------
class Game:
    def __init__(self):
        pygame.init()
        pygame.display.set_caption("Blackout: The Underground Table")
        self.screen = pygame.display.set_mode((WIDTH, HEIGHT), pygame.SCALED | pygame.RESIZABLE)
        self.clock = pygame.time.Clock()
        self.time = 0.0
        self.scene = "menu"

        # Build the look of the room (takes a moment at startup)
        self.room = build_room()
        self.darkness, self.glow = build_lighting()
        sprites = [make_smoke_sprite(s) for s in range(4)]
        self.smoke = [SmokeParticle(sprites, initial=True) for _ in range(44)]
        self.dust = [Dust() for _ in range(36)]

        # Title
        title_font = load_font(104, bold=True)
        self.title = spaced_text(title_font, "BLACKOUT", (240, 214, 150), 14)
        self.title_glow = make_glow(self.title, 1.0)
        self.subtitle = spaced_text(load_font(25), "THE UNDERGROUND TABLE", GOLD, 9)
        self.small_font = load_font(22)
        self.body_font = load_font(30)

        cx = WIDTH // 2
        self.menu_buttons = {
            "start": Button("Start Game", (cx, 340)),
            "settings": Button("Settings", (cx, 418)),
            "exit": Button("Exit", (cx, 496)),
        }
        self.back_button = Button("Back", (cx, 560), (260, 56))
        self.smoke_button = Button("", (cx, 330), (440, 60))
        self.flicker_button = Button("", (cx, 408), (440, 60))
        self.fullscreen_button = Button("Toggle Fullscreen (F11)", (cx, 486), (440, 60))

        shot = os.environ.get("BLACKOUT_SCREENSHOT")
        self.screenshot_path = shot
        self.frame = 0

    # ---- input -----------------------------------------------------------
    def handle_click(self, pos):
        if self.scene == "menu":
            if self.menu_buttons["start"].is_over(pos):
                self.scene = "start"
            elif self.menu_buttons["settings"].is_over(pos):
                self.scene = "settings"
            elif self.menu_buttons["exit"].is_over(pos):
                self.quit()
        elif self.scene == "start":
            if self.back_button.is_over(pos):
                self.scene = "menu"
        elif self.scene == "settings":
            if self.back_button.is_over(pos):
                self.scene = "menu"
            elif self.smoke_button.is_over(pos):
                settings["smoke"] = not settings["smoke"]
            elif self.flicker_button.is_over(pos):
                settings["flicker"] = not settings["flicker"]
            elif self.fullscreen_button.is_over(pos):
                pygame.display.toggle_fullscreen()

    def quit(self):
        pygame.quit()
        sys.exit(0)

    # ---- per-frame work ---------------------------------------------------
    def update(self, dt):
        self.time += dt
        mouse = pygame.mouse.get_pos()
        if settings["smoke"]:
            for p in self.smoke:
                p.update(dt)
        for d in self.dust:
            d.update(dt, self.time)
        for b in self.active_buttons():
            b.update(mouse, dt)

    def active_buttons(self):
        if self.scene == "menu":
            return list(self.menu_buttons.values())
        if self.scene == "start":
            return [self.back_button]
        return [self.smoke_button, self.flicker_button, self.fullscreen_button, self.back_button]

    # ---- drawing ----------------------------------------------------------
    def draw(self):
        s = self.screen
        s.blit(self.room, (0, 0))
        s.blit(self.glow, (0, 0), special_flags=pygame.BLEND_RGB_ADD)

        if settings["smoke"]:
            for p in self.smoke:
                p.draw(s)

        # Shadows go on top of the room and the smoke. This is what makes the
        # smoke visible only inside the light.
        flick = 1.0
        if settings["flicker"]:
            flick = 0.965 + 0.025 * math.sin(self.time * 7.3) + 0.01 * math.sin(self.time * 17.1 + 1.3)
        self.darkness.set_alpha(int(255 * clamp(flick)))
        s.blit(self.darkness, (0, 0))

        for d in self.dust:
            d.draw(s, self.time)

        if self.scene == "menu":
            self.draw_menu()
        elif self.scene == "start":
            self.draw_start()
        else:
            self.draw_settings()

    def draw_title(self):
        s = self.screen
        s.blit(self.title_glow, self.title_glow.get_rect(center=(WIDTH // 2, 168)),
               special_flags=pygame.BLEND_RGB_ADD)
        s.blit(self.title, self.title.get_rect(center=(WIDTH // 2, 168)))
        s.blit(self.subtitle, self.subtitle.get_rect(center=(WIDTH // 2, 246)))
        pygame.draw.line(s, GOLD_DIM, (WIDTH // 2 - 190, 276), (WIDTH // 2 + 190, 276), 1)

    def draw_menu(self):
        self.draw_title()
        for b in self.menu_buttons.values():
            b.draw(self.screen)

    def draw_start(self):
        s = self.screen
        text = spaced_text(load_font(46, bold=True), "THE TABLE IS BEING SET", GOLD_BRIGHT, 6)
        s.blit(text, text.get_rect(center=(WIDTH // 2, 250)))
        line = self.body_font.render("The game itself comes in the next stage of the project.", True, CREAM)
        s.blit(line, line.get_rect(center=(WIDTH // 2, 340)))
        self.back_button.draw(s)

    def draw_settings(self):
        s = self.screen
        text = spaced_text(load_font(46, bold=True), "SETTINGS", GOLD_BRIGHT, 8)
        s.blit(text, text.get_rect(center=(WIDTH // 2, 210)))
        self.smoke_button.label = "Smoke: " + ("On" if settings["smoke"] else "Off")
        self.flicker_button.label = "Lamp flicker: " + ("On" if settings["flicker"] else "Off")
        for b in (self.smoke_button, self.flicker_button, self.fullscreen_button, self.back_button):
            b.draw(s)

    # ---- main loop --------------------------------------------------------
    def run(self):
        while True:
            dt = min(self.clock.tick(FPS) / 1000.0, 0.05)
            for event in pygame.event.get():
                if event.type == pygame.QUIT:
                    self.quit()
                elif event.type == pygame.MOUSEBUTTONDOWN and event.button == 1:
                    self.handle_click(event.pos)
                elif event.type == pygame.KEYDOWN:
                    if event.key == pygame.K_F11:
                        pygame.display.toggle_fullscreen()
                    elif event.key == pygame.K_ESCAPE:
                        if self.scene == "menu":
                            self.quit()
                        else:
                            self.scene = "menu"
            self.update(dt)
            self.draw()
            pygame.display.flip()

            self.frame += 1
            if self.screenshot_path and self.frame == 120:
                pygame.image.save(self.screen, self.screenshot_path)
                self.quit()


if __name__ == "__main__":
    Game().run()
