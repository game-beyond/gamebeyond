// host tool: HLSL -> DXIL through the DXC library inside the user's own copy of
// D3DMetal (Microsoft's DirectX Shader Compiler, built by Apple). Interface
// declarations only; no Apple or Microsoft file is included here.
//
// usage: dxilgen <libdxcompiler.dylib> <in.hlsl> <target> <out.dxil>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <string>
#include <vector>

struct Guid { uint32_t a; uint16_t b, c; uint8_t d[8]; };

static const Guid CLSID_DxcCompiler = {0x73e22d93, 0xe6ce, 0x47f3, {0xb5, 0xbf, 0xf0, 0x66, 0x4f, 0x39, 0xc1, 0xb0}};
static const Guid IID_DxcCompiler3 = {0x228b4687, 0x5a6a, 0x4730, {0x90, 0x0c, 0x97, 0x02, 0xb2, 0x20, 0x3f, 0x54}};
static const Guid IID_DxcResult = {0x58346cda, 0xdde7, 0x4497, {0x94, 0x61, 0x6f, 0x87, 0xaf, 0x5e, 0x06, 0x59}};

struct Unknown {
  virtual int32_t QueryInterface(const Guid &, void **) = 0;
  virtual uint32_t AddRef() = 0;
  virtual uint32_t Release() = 0;
};
struct Blob : Unknown {
  virtual void *GetBufferPointer() = 0;
  virtual size_t GetBufferSize() = 0;
};
struct BlobEncoding : Blob {
  virtual int32_t GetEncoding(int32_t *, uint32_t *) = 0;
};
struct OperationResult : Unknown {
  virtual int32_t GetStatus(int32_t *) = 0;
  virtual int32_t GetResult(Blob **) = 0;
  virtual int32_t GetErrorBuffer(BlobEncoding **) = 0;
};
struct IncludeHandler;
struct DxcBuffer { const void *data; size_t size; uint32_t encoding; };
struct DxcCompiler3 : Unknown {
  virtual int32_t Compile(const DxcBuffer *, const wchar_t **, uint32_t, IncludeHandler *, const Guid &, void **) = 0;
  virtual int32_t Disassemble(const DxcBuffer *, const Guid &, void **) = 0;
};

int main(int argc, char **argv) {
  if (argc != 5) { fprintf(stderr, "usage: dxilgen lib in.hlsl target out.dxil\n"); return 2; }
  void *library = dlopen(argv[1], RTLD_NOW);
  if (!library) { fprintf(stderr, "%s\n", dlerror()); return 1; }
  auto create = (int32_t (*)(const Guid &, const Guid &, void **))dlsym(library, "DxcCreateInstance");
  DxcCompiler3 *compiler = nullptr;
  if (!create || create(CLSID_DxcCompiler, IID_DxcCompiler3, (void **)&compiler) != 0 || !compiler) {
    fprintf(stderr, "no DxcCompiler3\n");
    return 1;
  }
  std::string source;
  FILE *file = fopen(argv[2], "rb");
  if (!file) { perror(argv[2]); return 1; }
  char chunk[4096];
  size_t got;
  while ((got = fread(chunk, 1, sizeof chunk, file)) > 0) source.append(chunk, got);
  fclose(file);

  std::wstring target(argv[3], argv[3] + strlen(argv[3]));
  const wchar_t *arguments[] = {L"-T", target.c_str(), L"-E", L"main", L"-O3", L"-Qstrip_debug", L"-Qstrip_reflect"};
  DxcBuffer buffer = {source.data(), source.size(), 0};
  OperationResult *result = nullptr;
  int32_t hr = compiler->Compile(&buffer, arguments, 7, nullptr, IID_DxcResult, (void **)&result);
  if (hr != 0 || !result) { fprintf(stderr, "Compile failed 0x%08x\n", (unsigned)hr); return 1; }
  int32_t status = -1;
  result->GetStatus(&status);
  BlobEncoding *errors = nullptr;
  result->GetErrorBuffer(&errors);
  if (errors && errors->GetBufferSize() > 1)
    fprintf(stderr, "%.*s\n", (int)errors->GetBufferSize(), (const char *)errors->GetBufferPointer());
  if (status != 0) return 1;
  Blob *object = nullptr;
  result->GetResult(&object);
  if (!object) { fprintf(stderr, "no object\n"); return 1; }
  file = fopen(argv[4], "wb");
  if (!file) { perror(argv[4]); return 1; }
  fwrite(object->GetBufferPointer(), 1, object->GetBufferSize(), file);
  fclose(file);
  printf("%zu bytes\n", object->GetBufferSize());
  return 0;
}
