#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <GL/gl.h>

static unsigned pathDraws, indexedPathDraws, compositorDraws, fallbackReads, testReads, pixelUploads;

static GLint FramebufferBinding(GLenum binding)
{
    GLint fbo = 0;
    glGetIntegerv(binding, &fbo);
    return fbo;
}

void glDrawArrays(GLenum mode, GLint first, GLsizei count)
{
    static void (*next)(GLenum, GLint, GLsizei);
    if (!next) next = dlsym(RTLD_NEXT, "glDrawArrays");
    if (FramebufferBinding(GL_DRAW_FRAMEBUFFER_BINDING)) pathDraws++;
    else compositorDraws++;
    next(mode, first, count);
}

void glDrawElements(GLenum mode, GLsizei count, GLenum type, const void *indices)
{
    static void (*next)(GLenum, GLsizei, GLenum, const void *);
    if (!next) next = dlsym(RTLD_NEXT, "glDrawElements");
    if (FramebufferBinding(GL_DRAW_FRAMEBUFFER_BINDING)) indexedPathDraws++;
    else compositorDraws++;
    next(mode, count, type, indices);
}

void glReadPixels(GLint x, GLint y, GLsizei width, GLsizei height, GLenum format, GLenum type, void *pixels)
{
    static void (*next)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
    if (!next) next = dlsym(RTLD_NEXT, "glReadPixels");
    if (FramebufferBinding(GL_READ_FRAMEBUFFER_BINDING)) fallbackReads++;
    else testReads++;
    next(x, y, width, height, format, type, pixels);
}

void glTexImage2D(GLenum target, GLint level, GLint internalFormat, GLsizei width, GLsizei height,
    GLint border, GLenum format, GLenum type, const void *pixels)
{
    static void (*next)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *);
    if (!next) next = dlsym(RTLD_NEXT, "glTexImage2D");
    if (pixels) pixelUploads++;
    next(target, level, internalFormat, width, height, border, format, type, pixels);
}

void glTexSubImage2D(GLenum target, GLint level, GLint x, GLint y, GLsizei width, GLsizei height,
    GLenum format, GLenum type, const void *pixels)
{
    static void (*next)(GLenum, GLint, GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, const void *);
    if (!next) next = dlsym(RTLD_NEXT, "glTexSubImage2D");
    if (pixels) pixelUploads++;
    next(target, level, x, y, width, height, format, type, pixels);
}

__attribute__((destructor))
static void Report(void)
{
    fprintf(stderr, "GL trace: backing draws=%u (%u indexed), compositor draws=%u, "
        "backing readbacks=%u, test readbacks=%u, pixel uploads=%u\n",
        pathDraws + indexedPathDraws, indexedPathDraws, compositorDraws, fallbackReads, testReads, pixelUploads);
    if (!indexedPathDraws || !compositorDraws || fallbackReads || pixelUploads) _Exit(3);
}
