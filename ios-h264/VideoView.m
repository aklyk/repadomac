#import "VideoView.h"
#import "RegionZoom.h"
#import <CoreVideo/CVOpenGLESTextureCache.h>
#import <OpenGLES/ES2/gl.h>

static GLuint compileShader(GLenum type, const GLchar *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, NULL);
    glCompileShader(shader);
    GLint ok;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok) return shader;
    glDeleteShader(shader);
    return 0;
}

@implementation VideoView {
    CVOpenGLESTextureCacheRef _cache;
    CVPixelBufferRef _current;
    CVPixelBufferRef _fullFrame;
    GLuint _program;
    GLint _ySampler, _uvSampler;
    CGSize _videoSize;
    CGRect _sourceRegion, _frameRegion;
    BOOL _drew;
    BOOL _reportedTextureError;
}

- (id)initWithFrame:(CGRect)frame {
    EAGLContext *context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    self = [super initWithFrame:frame context:context];
    [context release];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        self.enableSetNeedsDisplay = NO;
        self.multipleTouchEnabled = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _sourceRegion = _frameRegion = IPSFullVideoRegion();
    }
    return self;
}

- (BOOL)prepare {
    if (_program && _cache) return YES;
    if (!_cache && CVOpenGLESTextureCacheCreate(kCFAllocatorDefault, NULL, self.context, NULL, &_cache) != noErr)
        return NO;
    const char *vertex =
        "attribute vec2 position, uv; varying mediump vec2 tex;"
        "void main() { tex=uv; gl_Position=vec4(position,0.0,1.0); }";
    const char *fragment =
        "precision mediump float; varying vec2 tex; uniform sampler2D yTex, uvTex;"
        "void main() {"
        "float y=1.1644*(texture2D(yTex,tex).r-0.06275);"
        "vec2 uv=texture2D(uvTex,tex).ra-vec2(0.5);"
        "gl_FragColor=vec4(y+1.7927*uv.y,y-0.2132*uv.x-0.5329*uv.y,y+2.1124*uv.x,1.0);"
        "}";
    GLuint vs = compileShader(GL_VERTEX_SHADER, vertex);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, fragment);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return NO;
    }
    GLuint program = glCreateProgram();
    glAttachShader(program, vs);
    glAttachShader(program, fs);
    glBindAttribLocation(program, 0, "position");
    glBindAttribLocation(program, 1, "uv");
    glLinkProgram(program);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint ok;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    if (!ok) { glDeleteProgram(program); return NO; }
    _program = program;
    _ySampler = glGetUniformLocation(program, "yTex");
    _uvSampler = glGetUniformLocation(program, "uvTex");
    return YES;
}

- (CGSize)videoSize { return _videoSize; }

- (CGRect)videoRect {
    return IPSFitVideoRegion(self.bounds, _videoSize, _sourceRegion);
}

- (CGRect)sourceRegion { return _sourceRegion; }

- (void)setSourceRegion:(CGRect)region {
    region = CGRectIntersection(region, IPSFullVideoRegion());
    if (CGRectIsEmpty(region)) region = IPSFullVideoRegion();
    if (CGRectEqualToRect(_sourceRegion, region)) return;
    _sourceRegion = region;
    if (!CGRectEqualToRect(_frameRegion, IPSFullVideoRegion()) && !IPSRegionsMatch(_frameRegion, region)) {
        // Restore the last full frame immediately while the Mac changes its
        // capture back. The decoder queue remains the same size.
        if (_current) CVPixelBufferRelease(_current);
        _current = _fullFrame;
        _fullFrame = NULL;
        _frameRegion = IPSFullVideoRegion();
    }
    if (_current) [self display];
}

- (BOOL)displayVideo:(CVPixelBufferRef)buffer region:(CGRect)region {
    CGRect full = IPSFullVideoRegion();
    BOOL isFull = CGRectEqualToRect(region, full);
    if (!isFull && !IPSRegionsMatch(_sourceRegion, region)) return NO;
    _videoSize = CGSizeMake(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer));
    // Keep the displayed surface available when the stream is static. Zoom
    // redraws that surface in place without copying it or queuing frames.
    if (_current != buffer) {
        CVPixelBufferRetain(buffer);
        if (isFull && _fullFrame) {
            CVPixelBufferRelease(_fullFrame);
            _fullFrame = NULL;
        } else if (!isFull && _current && CGRectEqualToRect(_frameRegion, full)) {
            _fullFrame = _current;
            _current = NULL;
        }
        if (_current) CVPixelBufferRelease(_current);
        _current = buffer;
    }
    _frameRegion = region;
    _drew = NO;
    [self display];
    return _drew;
}

static void bindTexture(GLenum unit, CVOpenGLESTextureRef ref) {
    glActiveTexture(unit);
    glBindTexture(GL_TEXTURE_2D, CVOpenGLESTextureGetName(ref));
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
}

- (void)drawRect:(CGRect)rect {
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    if (!_current || ![self prepare]) return;
    if (CVPixelBufferGetPlaneCount(_current) != 2) {
        if (!_reportedTextureError) {
            _reportedTextureError = YES;
            NSLog(@"H264 decoded pixel format %08x, planes %zu", (unsigned)CVPixelBufferGetPixelFormatType(_current),
                  CVPixelBufferGetPlaneCount(_current));
        }
        return;
    }
    CVOpenGLESTextureRef y = NULL, uv = NULL;
    CVReturn result = CVOpenGLESTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, _current,
        NULL, GL_TEXTURE_2D, GL_LUMINANCE, (GLsizei)CVPixelBufferGetWidthOfPlane(_current, 0),
        (GLsizei)CVPixelBufferGetHeightOfPlane(_current, 0), GL_LUMINANCE, GL_UNSIGNED_BYTE, 0, &y);
    if (result == kCVReturnSuccess)
        result = CVOpenGLESTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, _current,
            NULL, GL_TEXTURE_2D, GL_LUMINANCE_ALPHA, (GLsizei)CVPixelBufferGetWidthOfPlane(_current, 1),
            (GLsizei)CVPixelBufferGetHeightOfPlane(_current, 1), GL_LUMINANCE_ALPHA, GL_UNSIGNED_BYTE, 1, &uv);
    if (result == kCVReturnSuccess) {
        CGRect fit = [self videoRect];
        CGFloat scale = self.contentScaleFactor;
        glViewport((GLint)(fit.origin.x * scale), (GLint)(fit.origin.y * scale),
                   (GLsizei)(fit.size.width * scale), (GLsizei)(fit.size.height * scale));
        glUseProgram(_program);
        bindTexture(GL_TEXTURE0, y);
        bindTexture(GL_TEXTURE1, uv);
        glUniform1i(_ySampler, 0);
        glUniform1i(_uvSampler, 1);
        CGRect texture = CGRectEqualToRect(_frameRegion, IPSFullVideoRegion()) ? _sourceRegion : IPSFullVideoRegion();
        GLfloat left = CGRectGetMinX(texture), right = CGRectGetMaxX(texture);
        GLfloat top = CGRectGetMinY(texture), bottom = CGRectGetMaxY(texture);
        const GLfloat vertices[] = {-1,-1, left,bottom, 1,-1, right,bottom, -1,1, left,top, 1,1, right,top};
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), vertices);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), vertices + 2);
        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        _drew = (glGetError() == GL_NO_ERROR);
    } else if (!_reportedTextureError) {
        _reportedTextureError = YES;
        NSLog(@"H264 decoder texture cache: %d", (int)result);
    }
    if (y) CFRelease(y);
    if (uv) CFRelease(uv);
    CVOpenGLESTextureCacheFlush(_cache, 0);
}

- (void)dealloc {
    [EAGLContext setCurrentContext:self.context];
    if (_program) glDeleteProgram(_program);
    if (_cache) CFRelease(_cache);
    if (_current) CVPixelBufferRelease(_current);
    if (_fullFrame) CVPixelBufferRelease(_fullFrame);
    [EAGLContext setCurrentContext:nil];
    [super dealloc];
}
@end
