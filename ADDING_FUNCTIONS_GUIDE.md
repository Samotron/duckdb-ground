# Guide: Adding Functions to the DuckDB AGS Extension

This guide explains how to add new functions to the DuckDB extension, using the current implementation as examples. The extension uses **arena allocations** for clean memory management.

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Memory Management with Arenas](#memory-management-with-arenas)
3. [Adding a Scalar Function](#adding-a-scalar-function)
4. [Adding a Table Function](#adding-a-table-function)
5. [Build and Test](#build-and-test)
6. [Troubleshooting](#troubleshooting)

---

## Architecture Overview

The extension consists of three layers:

```
┌─────────────────────────────────────────┐
│  DuckDB Extension (C)                   │  src/extension.c
│  - Registers functions                  │
│  - Calls Zig C API                      │
└─────────────────────────────────────────┘
              │
              ▼
┌─────────────────────────────────────────┐
│  AGS C API (Zig)                        │  src/ags/ags_c_api.zig
│  - export functions for C               │
│  - Creates arenas for memory            │
│  - Converts Zig data → C data           │
└─────────────────────────────────────────┘
              │
              ▼
┌─────────────────────────────────────────┐
│  AGS Parser (Zig)                       │  src/ags/ags_parser.zig
│  - Pure Zig implementation              │
│  - Parses AGS files                     │
└─────────────────────────────────────────┘
```

---

## Memory Management with Arenas

### Why Arenas?

The extension uses **arena allocators** for clean, leak-free memory management:

- **One arena per function call**: Each exported function creates its own arena
- **Simple cleanup**: Free everything at once by calling `arena.deinit()`
- **No manual tracking**: Don't need to track individual allocations

### Arena Pattern

```zig
export fn my_function(input: [*:0]const u8) ?*MyResult {
    // 1. Create arena
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    // 2. Do work with allocator
    const data = doWork(allocator, input) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    // 3. Store arena in result struct
    const result = allocator.create(MyResult) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    result.* = .{
        .data = data,
        .arena = arena,  // Important! Store for later cleanup
    };
    
    return result;
}

export fn my_free_function(result: ?*MyResult) void {
    if (result) |r| {
        // Cast void* back to arena pointer
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(r.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
```

### Key Points

- Always create arenas with `base_allocator.create()`
- Always deinit AND destroy in free functions
- Use `.arena = arena` to store arena in result structs (as `void*` for C compatibility)
- Cast back with `@ptrCast(@alignCast(...))` when freeing

---

## Adding a Scalar Function

Scalar functions take inputs and return a single value per row.

### Example: `ags_list_tables`

Returns a comma-separated list of table names from an AGS file.

#### Step 1: Add the C function in `src/extension.c`

```c
// Scalar function to list available tables in an AGS file
static void ags_list_tables_function(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    idx_t input_size = duckdb_data_chunk_get_size(input);
    
    // Get input vector (file path)
    duckdb_vector file_path_vec = duckdb_data_chunk_get_vector(input, 0);
    duckdb_string_t* file_path_data = (duckdb_string_t*)duckdb_vector_get_data(file_path_vec);
    
    for (idx_t row = 0; row < input_size; row++) {
        // Extract file path string
        const char* file_path_str = duckdb_string_t_data(&file_path_data[row]);
        uint32_t file_path_len = duckdb_string_t_length(file_path_data[row]);
        
        // Create null-terminated string for C API
        char* file_path = (char*)malloc(file_path_len + 1);
        memcpy(file_path, file_path_str, file_path_len);
        file_path[file_path_len] = '\0';
        
        // Call Zig function
        CAgsTableList* table_list = ags_get_table_list(file_path);
        if (!table_list) {
            duckdb_vector_assign_string_element(output, row, "ERROR: Could not read AGS file");
            free(file_path);
            continue;
        }
        
        // Process results
        // ... (format output, etc.)
        
        // Clean up
        ags_free_table_list(table_list);
        free(file_path);
    }
}
```

#### Step 2: Register the function in `DUCKDB_EXTENSION_ENTRYPOINT`

```c
DUCKDB_EXTENSION_ENTRYPOINT(duckdb_connection conn, duckdb_extension_info info, struct duckdb_extension_access *access) {
    // Create scalar function
    duckdb_scalar_function my_func = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(my_func, "ags_list_tables");
    
    // Add parameters (VARCHAR for file path)
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_scalar_function_add_parameter(my_func, varchar_type);
    duckdb_scalar_function_set_return_type(my_func, varchar_type);
    duckdb_destroy_logical_type(&varchar_type);
    
    // Set function pointer
    duckdb_scalar_function_set_function(my_func, ags_list_tables_function);
    
    // Register
    if (duckdb_register_scalar_function(conn, my_func) == DuckDBError) {
        access->set_error(info, "Failed to register ags_list_tables function");
        duckdb_destroy_scalar_function(&my_func);
        return false;
    }
    duckdb_destroy_scalar_function(&my_func);
    
    return true;
}
```

#### Step 3: Add Zig C API function in `src/ags/ags_c_api.zig`

```zig
// C-compatible structure for results
pub const CAgsTableList = extern struct {
    count: usize,
    names: [*][*:0]const u8,
    arena: *std.heap.ArenaAllocator,  // Store arena for cleanup
};

// Export function
export fn ags_get_table_list(file_path: [*:0]const u8) ?*CAgsTableList {
    const path = std.mem.span(file_path);
    
    // Create arena for this call's allocations
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    // Call Zig parser
    const table_names = ags.getAvailableTables(allocator, path) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    // Create C-compatible result
    const list = allocator.create(CAgsTableList) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    const c_names = allocator.alloc([*:0]const u8, table_names.items.len) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    for (table_names.items, 0..) |name, i| {
        c_names[i] = toCString(allocator, name) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        };
    }
    
    list.* = .{
        .count = c_names.len,
        .names = c_names.ptr,
        .arena = arena,  // Store arena for later cleanup
    };
    
    return list;
}

// Free function
export fn ags_free_table_list(list: ?*CAgsTableList) void {
    if (list) |l| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(l.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
```

#### Step 4: Update C struct definition

Add matching struct definition in `src/extension.c`:

```c
typedef struct CAgsTableList {
    size_t count;
    const char** names;
    void* arena;  // Opaque arena pointer for cleanup
} CAgsTableList;

extern CAgsTableList* ags_get_table_list(const char* file_path);
extern void ags_free_table_list(CAgsTableList* list);
```

---

## Adding a Table Function

Table functions return multiple rows and columns, like a virtual table.

### Example: `read_ags`

Reads a specific table from an AGS file and returns all rows.

#### Step 1: Define bind data structure in `src/extension.c`

```c
typedef struct {
    char* file_path;
    char* table_name;
    CAgsTable* ags_table;
    idx_t current_row;
} ags_bind_data;
```

#### Step 2: Implement bind function

```c
static void ags_read_bind(duckdb_bind_info info) {
    // Get parameters
    duckdb_value file_path_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value table_name_val = duckdb_bind_get_parameter(info, 1);
    
    const char* file_path = duckdb_get_varchar(file_path_val);
    const char* table_name = duckdb_get_varchar(table_name_val);
    
    // Load AGS table via Zig API
    CAgsTable* ags_table = ags_get_table(file_path, table_name);
    if (!ags_table) {
        duckdb_bind_set_error(info, "Failed to load AGS table");
        return;
    }
    
    // Set up output columns based on table schema
    for (idx_t i = 0; i < ags_table->column_count; i++) {
        const char* col_name = ags_table->headings[i];
        duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
        duckdb_bind_add_result_column(info, col_name, varchar_type);
        duckdb_destroy_logical_type(&varchar_type);
    }
    
    // Store bind data
    ags_bind_data* bind_data = (ags_bind_data*)duckdb_malloc(sizeof(ags_bind_data));
    bind_data->file_path = strdup(file_path);
    bind_data->table_name = strdup(table_name);
    bind_data->ags_table = ags_table;
    bind_data->current_row = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, NULL);
}
```

#### Step 3: Implement init function (optional)

```c
static void ags_read_init(duckdb_init_info info) {
    // Nothing needed for this simple case
}
```

#### Step 4: Implement main function

```c
static void ags_read_function(duckdb_function_info info, duckdb_data_chunk output) {
    ags_bind_data* bind_data = (ags_bind_data*)duckdb_function_get_bind_data(info);
    CAgsTable* table = bind_data->ags_table;
    
    idx_t output_size = 0;
    idx_t max_rows = duckdb_vector_size();
    
    // Fill output chunk with data
    while (bind_data->current_row < table->row_count && output_size < max_rows) {
        idx_t row_idx = bind_data->current_row;
        
        // Fill each column
        for (idx_t col = 0; col < table->column_count; col++) {
            duckdb_vector vec = duckdb_data_chunk_get_vector(output, col);
            const char* cell_value = table->data[row_idx][col];
            duckdb_vector_assign_string_element_len(vec, output_size, cell_value, strlen(cell_value));
        }
        
        output_size++;
        bind_data->current_row++;
    }
    
    duckdb_data_chunk_set_size(output, output_size);
}
```

#### Step 5: Register table function

```c
DUCKDB_EXTENSION_ENTRYPOINT(...) {
    // Create table function
    duckdb_table_function read_func = duckdb_create_table_function();
    duckdb_table_function_set_name(read_func, "read_ags");
    
    // Add parameters (file_path, table_name)
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_table_function_add_parameter(read_func, varchar_type);
    duckdb_table_function_add_parameter(read_func, varchar_type);
    duckdb_destroy_logical_type(&varchar_type);
    
    // Set function pointers
    duckdb_table_function_set_bind(read_func, ags_read_bind);
    duckdb_table_function_set_init(read_func, ags_read_init);
    duckdb_table_function_set_function(read_func, ags_read_function);
    
    // Register
    if (duckdb_register_table_function(conn, read_func) == DuckDBError) {
        access->set_error(info, "Failed to register read_ags function");
        duckdb_destroy_table_function(&read_func);
        return false;
    }
    duckdb_destroy_table_function(&read_func);
    
    return true;
}
```

#### Step 6: Add Zig C API function

```zig
pub const CAgsTable = extern struct {
    name: [*:0]const u8,
    column_count: usize,
    row_count: usize,
    headings: [*][*:0]const u8,
    units: [*][*:0]const u8,
    types: [*][*:0]const u8,
    data: [*][*][*:0]const u8,
    arena: *std.heap.ArenaAllocator,  // Arena for cleanup
};

export fn ags_get_table(file_path: [*:0]const u8, table_name: [*:0]const u8) ?*CAgsTable {
    const path = std.mem.span(file_path);
    const name = std.mem.span(table_name);
    
    // Create arena
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    // Get table from parser
    var table = ags.getTable(allocator, path, name) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    defer table.deinit();
    
    // Create C-compatible structure
    const c_table = allocator.create(CAgsTable) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    // Convert data (similar to table list example)
    // ... (convert headings, units, types, data rows)
    
    c_table.* = .{
        .name = c_name,
        .column_count = c_headings.len,
        .row_count = c_data.len,
        .headings = c_headings.ptr,
        .units = c_units.ptr,
        .types = c_types.ptr,
        .data = c_data.ptr,
        .arena = arena,
    };
    
    return c_table;
}

export fn ags_free_table(table: ?*CAgsTable) void {
    if (table) |t| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(t.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
```

---

## Build and Test

### Build Commands

```bash
# From project root
cd /home/samotron/dev/duckdb-ground

# Build the extension
zig build --build-file build.zig

# Add DuckDB metadata
python3 external/extension-template-c/extension-ci-tools/scripts/append_extension_metadata.py \
  -l zig-out/lib/libextension.so \
  -n extension \
  -o zig-out/lib/extension.duckdb_extension \
  -dv v1.2.0 \
  -ev v0.1.0 \
  -p linux_amd64
```

### Test Your Function

```bash
# Scalar function
duckdb -unsigned -c "
  LOAD 'zig-out/lib/extension.duckdb_extension';
  SELECT ags_list_tables('src/ags/test.ags');
"

# Table function
duckdb -unsigned -c "
  LOAD 'zig-out/lib/extension.duckdb_extension';
  SELECT * FROM read_ags('src/ags/test.ags', 'LOCA') LIMIT 5;
"
```

---

## Troubleshooting

### Segfault on Function Call

**Problem**: Extension crashes when calling your function.

**Common causes**:
1. **Struct mismatch**: C and Zig structs don't match
   - Check field order and types match exactly
   - Remember to add `arena: void*` field in C struct

2. **Missing arena cast**: Forgot to cast arena pointer when freeing
   ```zig
   // Wrong
   l.arena.deinit()
   
   // Correct
   const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(l.arena));
   arena_ptr.deinit();
   ```

3. **Not storing arena**: Forgot to include arena in result struct
   ```zig
   // Wrong - arena will leak and pointer will dangle
   const result = allocator.create(MyResult) catch ...;
   result.* = .{ .data = data };  // Missing .arena = arena
   
   // Correct
   result.* = .{ .data = data, .arena = arena };
   ```

### Memory Leaks

**Problem**: Memory usage grows over time.

**Solution**: Make sure every exported function that allocates:
1. Creates an arena
2. Stores arena in result struct
3. Has a matching `_free` function that deinits the arena

### Function Not Found

**Problem**: DuckDB says function doesn't exist.

**Check**:
1. Function is registered in `DUCKDB_EXTENSION_ENTRYPOINT`
2. Extension loads without errors: `LOAD 'path/to/extension.duckdb_extension';`
3. Function name matches between registration and SQL call

### Type Errors in Zig

**Problem**: Compiler errors about type mismatches.

**Common fixes**:
- Use `std.mem.span()` to convert `[*:0]const u8` to `[]const u8`
- Use `toCString()` helper to convert `[]const u8` to `[*:0]const u8`
- Remember `extern struct` fields must be C-compatible types

---

## Quick Reference

### Arena Pattern Checklist

- [ ] Create arena with `base_allocator.create(std.heap.ArenaAllocator)`
- [ ] Initialize with `arena.* = std.heap.ArenaAllocator.init(base_allocator)`
- [ ] Get allocator with `arena.allocator()`
- [ ] Store arena in result struct (`.arena = arena`)
- [ ] Write free function that casts and deinits arena
- [ ] Call `arena.deinit()` AND `base_allocator.destroy(arena_ptr)`

### C Types → Zig Types

| C Type | Zig Type |
|--------|----------|
| `const char*` | `[*:0]const u8` |
| `size_t` | `usize` |
| `const char**` | `[*][*:0]const u8` |
| `void*` | `*anyopaque` or specific pointer type |

### File Locations

- **C extension code**: `src/extension.c`
- **Zig C API**: `src/ags/ags_c_api.zig`
- **Zig parser**: `src/ags/ags_parser.zig`
- **Build script**: `build.zig`
- **Extension output**: `zig-out/lib/extension.duckdb_extension`

---

## Example: Adding a New Function

Let's say you want to add `ags_get_metadata(file_path)` that returns AGS version info.

### 1. Add to Zig parser (`ags_parser.zig`)

```zig
pub fn getMetadata(allocator: Allocator, file_path: []const u8) !AgsMetadata {
    // Implementation
}
```

### 2. Add C API wrapper (`ags_c_api.zig`)

```zig
pub const CAgsMetadata = extern struct {
    version: [*:0]const u8,
    date: [*:0]const u8,
    arena: *std.heap.ArenaAllocator,
};

export fn ags_get_metadata(file_path: [*:0]const u8) ?*CAgsMetadata {
    const arena = base_allocator.create(std.heap.ArenaAllocator) catch return null;
    arena.* = std.heap.ArenaAllocator.init(base_allocator);
    const allocator = arena.allocator();
    
    const metadata = ags.getMetadata(allocator, std.mem.span(file_path)) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    const result = allocator.create(CAgsMetadata) catch {
        arena.deinit();
        base_allocator.destroy(arena);
        return null;
    };
    
    result.* = .{
        .version = toCString(allocator, metadata.version) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        },
        .date = toCString(allocator, metadata.date) catch {
            arena.deinit();
            base_allocator.destroy(arena);
            return null;
        },
        .arena = arena,
    };
    
    return result;
}

export fn ags_free_metadata(metadata: ?*CAgsMetadata) void {
    if (metadata) |m| {
        const arena_ptr: *std.heap.ArenaAllocator = @ptrCast(@alignCast(m.arena));
        arena_ptr.deinit();
        base_allocator.destroy(arena_ptr);
    }
}
```

### 3. Add C function (`extension.c`)

```c
typedef struct CAgsMetadata {
    const char* version;
    const char* date;
    void* arena;
} CAgsMetadata;

extern CAgsMetadata* ags_get_metadata(const char* file_path);
extern void ags_free_metadata(CAgsMetadata* metadata);

static void ags_metadata_function(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    // Implementation similar to ags_list_tables
}
```

### 4. Register function

```c
DUCKDB_EXTENSION_ENTRYPOINT(...) {
    duckdb_scalar_function meta_func = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(meta_func, "ags_get_metadata");
    // ... (add parameters, set function, register)
}
```

### 5. Build and test!

```bash
zig build --build-file build.zig
python3 external/extension-template-c/extension-ci-tools/scripts/append_extension_metadata.py ...
duckdb -unsigned -c "LOAD '...'; SELECT ags_get_metadata('test.ags');"
```

---

## Summary

The key to adding functions is:

1. **Use arena allocations** - One arena per function call
2. **Store arena in result** - Always include arena pointer
3. **Match C and Zig structs** - Field order and types must match exactly
4. **Cast arena when freeing** - Use `@ptrCast(@alignCast(...))`
5. **Follow the pattern** - Look at existing functions as examples

Happy coding! 🎉
