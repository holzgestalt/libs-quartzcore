#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <QuartzCore/CAOffscreenContext.h>

#import "CABackingStore.h"
#import "CAGLTexture.h"
#include <cairo-gl.h>
#include <math.h>

extern CGContextRef opal_new_CGContext(cairo_surface_t *surface, CGSize size);

@protocol ProbeOpalBackend
+ (void)initializeBackend;
@end

@interface CALayer (ProbeBackingStore)
- (void)setBackingStore:(CABackingStore *)backingStore;
@end

enum { CanvasWidth = 192, CanvasHeight = 144 };

@interface TextureBackingStore : CABackingStore
- (instancetype)initWithDevice:(cairo_device_t *)device compositor:(CAOffscreenContext *)compositor;
@end

@implementation TextureBackingStore
{
    cairo_surface_t *_surface;
    CAOffscreenContext *_compositor;
}

- (instancetype)initWithDevice:(cairo_device_t *)device compositor:(CAOffscreenContext *)compositor
{
    self = [super init];
    if (!self) return nil;
    _compositor = [compositor retain];

    CAGLTexture *texture = [CAGLTexture new];
    [texture bind];
    [texture loadEmptyImageWithWidth:CanvasWidth height:CanvasHeight];
    [texture unbind];
    glFinish(); // Make the new storage visible to the shared EGL context.
    self.contentsTexture = texture;
    [texture release];

    _surface = cairo_gl_surface_create_for_texture(device, CAIRO_CONTENT_COLOR_ALPHA,
        self.contentsTexture.textureID, CanvasWidth, CanvasHeight);
    cairo_status_t status = cairo_surface_status(_surface);
    if (status != CAIRO_STATUS_SUCCESS || cairo_surface_get_type(_surface) != CAIRO_SURFACE_TYPE_GL) {
        fprintf(stderr, "Cannot wrap texture: %s\n", cairo_status_to_string(status));
        [self release];
        return nil;
    }
    _context = opal_new_CGContext(_surface, CGSizeMake(CanvasWidth, CanvasHeight));
    if (!_context || ![_compositor makeCurrent]) {
        [self release];
        return nil;
    }
    return self;
}

- (CGFloat)width { return CanvasWidth; }
- (CGFloat)height { return CanvasHeight; }

- (void)refresh
{
    cairo_surface_flush(_surface);
    cairo_status_t status = cairo_surface_status(_surface);
    if (status != CAIRO_STATUS_SUCCESS) {
        [NSException raise:@"TextureLayerProbe" format:@"Cairo surface: %s", cairo_status_to_string(status)];
    }
    glFinish(); // A sync point for the proof, before sampling in the other context.
    if (![_compositor makeCurrent]) {
        [NSException raise:@"TextureLayerProbe" format:@"Could not restore the compositor EGL context"];
    }
}

- (void)dealloc
{
    CGContextRelease(_context);
    _context = NULL;
    if (_surface) cairo_surface_destroy(_surface);
    [_compositor makeCurrent];
    [_compositor release];
    [super dealloc];
}
@end

@interface ProbeDrawing : NSObject
@property int curveOffset;
- (void)drawItemLayer:(CALayer *)layer inContext:(CGContextRef)context;
@end

@implementation ProbeDrawing
- (void)drawItemLayer:(CALayer *)layer inContext:(CGContextRef)context
{
    CGContextSetRGBFillColor(context, 0.94, 0.96, 0.98, 1);
    CGContextFillRect(context, layer.bounds);
    CGContextSetRGBFillColor(context, 0.13, 0.37, 0.76, 1);
    CGContextFillEllipseInRect(context, CGRectMake(46, 22, 100, 100));

    // The lower-left marker detects an upside-down texture.
    CGContextSetRGBFillColor(context, 0, 0.7, 0, 1);
    CGContextFillRect(context, CGRectMake(2, 3, 10, 10));

    NSBezierPath *path = [NSBezierPath bezierPath];
    path.lineWidth = 1;
    [path moveToPoint:NSMakePoint(56, 48 + self.curveOffset)];
    [path curveToPoint:NSMakePoint(136, 48 + self.curveOffset)
         controlPoint1:NSMakePoint(74, 80 + self.curveOffset)
         controlPoint2:NSMakePoint(118, 80 + self.curveOffset)];
    [[NSColor colorWithDeviceRed:0.99 green:0.72 blue:0.02 alpha:1.0] setStroke];
    [path stroke];
}
@end

@interface StrokeDelegate : NSObject
@property (retain) ProbeDrawing *drawing;
@end

@implementation StrokeDelegate
- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)context
{
    NSGraphicsContext *appKit = [NSGraphicsContext graphicsContextWithCGContext:context flipped:NO];
    if (!appKit || appKit.CGContext != context) {
        [NSException raise:@"TextureLayerProbe" format:@"AppKit context uses a different drawing surface"];
    }

    NSGraphicsContext *previous = [[NSGraphicsContext currentContext] retain];
    CGContextSaveGState(context);
    [NSGraphicsContext setCurrentContext:appKit];
    @try {
        [self.drawing drawItemLayer:layer inContext:context];
    } @finally {
        [NSGraphicsContext setCurrentContext:previous];
        [previous release];
        CGContextRestoreGState(context);
    }
}

- (void)dealloc
{
    [_drawing release];
    [super dealloc];
}
@end

static BOOL PixelMatches(int x, int y, int red, int green, int blue)
{
    GLubyte rgba[4] = {0};
    glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    BOOL passed = abs(rgba[0] - red) <= 2 && abs(rgba[1] - green) <= 2
               && abs(rgba[2] - blue) <= 2 && rgba[3] == 255;
    if (!passed) {
        fprintf(stderr, "Pixel (%d, %d) = %u %u %u %u, expected %d %d %d 255\n",
            x, y, rgba[0], rgba[1], rgba[2], rgba[3], red, green, blue);
    }
    return passed;
}

static double StrokeCoverage(int y)
{
    GLubyte rows[7][4] = {{0}};
    glReadPixels(96, y - 3, 1, 7, GL_RGBA, GL_UNSIGNED_BYTE, rows);
    double coverage = 0;
    for (int i = 0; i < 7; i++) coverage += fmax(0, rows[i][0] - 33.0) / (252.0 - 33.0);
    return coverage;
}

static void Composite(CARenderer *renderer)
{
    glViewport(0, 0, CanvasWidth, CanvasHeight);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glOrtho(0, CanvasWidth, 0, CanvasHeight, -1, 1);
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);

    [renderer addUpdateRect:renderer.bounds];
    [renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
    [renderer render];
    [renderer endFrame];
}

static BOOL RunFrames(CAOffscreenContext *compositor, cairo_device_t *device)
{
    @autoreleasepool {
        TextureBackingStore *backing = [[TextureBackingStore alloc] initWithDevice:device compositor:compositor];
        if (!backing) return NO;

        ProbeDrawing *drawing = [ProbeDrawing new];
        StrokeDelegate *delegate = [StrokeDelegate new];
        delegate.drawing = drawing;
        [drawing release];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CALayer *layer = [CALayer layer];
        layer.delegate = delegate;
        layer.opaque = YES;
        layer.bounds = CGRectMake(0, 0, CanvasWidth, CanvasHeight);
        layer.position = CGPointMake(CanvasWidth / 2.0, CanvasHeight / 2.0);
        [layer setBackingStore:backing];
        [CATransaction commit];

        CARenderer *renderer = [CARenderer rendererWithNSOpenGLContext:nil options:nil];
        renderer.layer = layer;
        renderer.bounds = layer.bounds;
        BOOL passed = YES;
        for (int frame = 0; frame < 2; frame++) {
            drawing.curveOffset = 10 * frame;
            [layer setNeedsDisplay];
            Composite(renderer);
            double coverage = StrokeCoverage(72 + drawing.curveOffset);
            GLenum error = glGetError();
            fprintf(stderr, "Frame %d: texture %u, 1 pt stroke coverage %.2f, GL error %#x\n",
                frame + 1, backing.contentsTexture.textureID, coverage, error);
            passed &= error == GL_NO_ERROR && coverage >= 0.55 && coverage <= 1.65;
            passed &= PixelMatches(6, 8, 0, 179, 0);
            passed &= PixelMatches(6, 135, 240, 245, 250);
            passed &= PixelMatches(96, 60, 33, 94, 194);
            if (frame == 1) passed &= PixelMatches(96, 71, 33, 94, 194);
        }
        layer.delegate = nil;
        [delegate release];
        [backing release];
        return passed;
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 2) return 2;
        NSBundle *backend = [NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[1]]];
        if (![backend load]) return 2;
        Class<ProbeOpalBackend> opal = NSClassFromString(@"OpalContext");
        if (!opal) return 2;
        [opal initializeBackend];

        CAOffscreenContext *compositor = [CAOffscreenContext new];
        if (![compositor makeCurrentWithWidth:CanvasWidth height:CanvasHeight]) return 2;
        fprintf(stderr, "OpenGL %s, renderer %s, Cairo %s\n", glGetString(GL_VERSION),
            glGetString(GL_RENDERER), cairo_version_string());

        EGLDisplay display = eglGetCurrentDisplay();
        EGLContext presentContext = eglGetCurrentContext();
        EGLint configId;
        if (!eglQueryContext(display, presentContext, EGL_CONFIG_ID, &configId)) return 2;
        EGLint attributes[] = { EGL_CONFIG_ID, configId, EGL_NONE };
        EGLConfig config;
        EGLint count;
        if (!eglChooseConfig(display, attributes, &config, 1, &count) || count != 1) return 2;

        EGLContext drawContext = eglCreateContext(display, config, presentContext, NULL);
        if (drawContext == EGL_NO_CONTEXT) return 2;
        cairo_device_t *device = cairo_egl_device_create(display, drawContext);
        cairo_status_t status = cairo_device_status(device);
        if (status != CAIRO_STATUS_SUCCESS) {
            fprintf(stderr, "Cairo EGL device: %s\n", cairo_status_to_string(status));
            return 2;
        }
        cairo_gl_device_set_thread_aware(device, 0);
        if (![compositor makeCurrent]) return 2;

        BOOL passed = RunFrames(compositor, device);
        cairo_device_destroy(device);
        eglDestroyContext(display, drawContext);
        [compositor release];
        fprintf(stderr, "Texture-backed mixed callback: %s\n", passed ? "PASS" : "FAIL");
        return passed ? 0 : 1;
    }
}
