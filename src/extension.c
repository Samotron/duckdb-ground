#define _POSIX_C_SOURCE 200809L
#include "duckdb_extension.h"
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdio.h>

// Important: this macro declares the external DuckDB API that will be provided at runtime
DUCKDB_EXTENSION_EXTERN

// C API structure definitions matching ags_c_api.zig
typedef struct CAgsTable {
    const char* name;
    size_t column_count;
    size_t row_count;
    const char** headings;
    const char** units;
    const char** types;
    const char*** data; // Array of rows, each row is array of cells
    void* arena; // Arena allocator pointer (opaque to C)
} CAgsTable;

typedef struct CAgsTableList {
    size_t count;
    const char** names;
    void* arena; // Arena allocator pointer (opaque to C)
} CAgsTableList;

// Zig AGS C API functions
extern CAgsTableList* ags_get_table_list(const char* file_path);
extern CAgsTable* ags_get_table(const char* file_path, const char* table_name);
extern void ags_free_table_list(CAgsTableList* list);
extern void ags_free_table(CAgsTable* table);

// Zig Description Parser C API functions
extern const char* desc_parser_parse(const char* description);
extern void desc_parser_free_result(const char* result);

// WMS C API structure definitions matching ags/wms/c_api.zig
typedef struct CGeologyPolygon {
    const char* wkt;
    uint8_t color_r;
    uint8_t color_g;
    uint8_t color_b;
    uint8_t color_a;
    size_t point_count;
    size_t simplified_point_count;
    // BGS metadata fields
    const char* lex_d;        // Lexicon description (e.g., "Lower Kinderscout Grit")
    const char* rcs_d;        // Rock classification (e.g., "Sandstone")
    const char* max_period;   // Maximum geological period (e.g., "Carboniferous")
    const char* min_period;   // Minimum geological period
    const char* max_age;      // Maximum age (e.g., "Namurian")
    const char* max_epoch;    // Maximum epoch
    const char* max_era;      // Maximum era (e.g., "Palaeozoic")
    const char* setting_d;    // Geological setting (e.g., "rivers")
    const char* environm_d;   // Environment description
} CGeologyPolygon;

typedef struct CGeologyResult {
    size_t polygon_count;
    CGeologyPolygon* polygons;
    const char* error_message;
    void* arena; // Arena allocator pointer (opaque to C)
} CGeologyResult;

// Zig WMS C API functions
extern CGeologyResult* wms_get_bedrock_geology(
    double xmin, double ymin, double xmax, double ymax,
    uint32_t width, uint32_t height, double simplify_epsilon);
extern CGeologyResult* wms_get_superficial_geology(
    double xmin, double ymin, double xmax, double ymax,
    uint32_t width, uint32_t height, double simplify_epsilon);
extern CGeologyResult* wms_get_artificial_ground(
    double xmin, double ymin, double xmax, double ymax,
    uint32_t width, uint32_t height, double simplify_epsilon);
extern CGeologyResult* wms_get_linear_features(
    double xmin, double ymin, double xmax, double ymax,
    uint32_t width, uint32_t height, double simplify_epsilon);
extern void wms_free_geology(CGeologyResult* result);

// Structure to hold bind data for the table function
typedef struct {
    char* file_path;
    char* table_name;
    CAgsTable* ags_table;
    idx_t current_row;
} ags_bind_data;

// Table function bind - called once to prepare the table function
static void ags_read_bind(duckdb_bind_info info) {
    // Get parameters: file_path and table_name
    duckdb_value file_path_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value table_name_val = duckdb_bind_get_parameter(info, 1);
    
    const char* file_path = duckdb_get_varchar(file_path_val);
    const char* table_name = duckdb_get_varchar(table_name_val);
    
    // Load the AGS table
    CAgsTable* ags_table = ags_get_table(file_path, table_name);
    if (!ags_table) {
        duckdb_bind_set_error(info, "Failed to load AGS table");
        return;
    }
    
    // Set up column types based on AGS metadata
    for (idx_t i = 0; i < ags_table->column_count; i++) {
        const char* col_name = ags_table->headings[i];
        
        // For now, treat all columns as VARCHAR
        // TODO: Parse AGS TYPE field to determine actual types
        duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
        duckdb_bind_add_result_column(info, col_name, varchar_type);
        duckdb_destroy_logical_type(&varchar_type);
    }
    
    // Create bind data
    ags_bind_data* bind_data = (ags_bind_data*)duckdb_malloc(sizeof(ags_bind_data));
    bind_data->file_path = strdup(file_path);
    bind_data->table_name = strdup(table_name);
    bind_data->ags_table = ags_table;
    bind_data->current_row = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, NULL);
}

// Table function init - called to initialize scan state
static void ags_read_init(duckdb_init_info info) {
    // Nothing special needed for init
}

// Table function main - called to produce data chunks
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

// Scalar function to list available tables in an AGS file
static void ags_list_tables_function(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    idx_t input_size = duckdb_data_chunk_get_size(input);
    
    duckdb_vector file_path_vec = duckdb_data_chunk_get_vector(input, 0);
    duckdb_string_t* file_path_data = (duckdb_string_t*)duckdb_vector_get_data(file_path_vec);
    
    for (idx_t row = 0; row < input_size; row++) {
        // Get the file path string
        const char* file_path_str = duckdb_string_t_data(&file_path_data[row]);
        
        // Allocate a null-terminated copy for the C API
        uint32_t file_path_len = duckdb_string_t_length(file_path_data[row]);
        char* file_path = (char*)malloc(file_path_len + 1);
        memcpy(file_path, file_path_str, file_path_len);
        file_path[file_path_len] = '\0';
        
        CAgsTableList* table_list = ags_get_table_list(file_path);
        if (!table_list) {
            duckdb_vector_assign_string_element(output, row, "ERROR: Could not read AGS file");
            free(file_path);
            continue;
        }
        
        // Create a comma-separated list of table names
        size_t total_len = 0;
        for (size_t i = 0; i < table_list->count; i++) {
            total_len += strlen(table_list->names[i]);
            if (i > 0) total_len += 2; // for ", "
        }
        
        char* result = (char*)malloc(total_len + 1);
        result[0] = '\0';
        
        for (size_t i = 0; i < table_list->count; i++) {
            if (i > 0) strcat(result, ", ");
            strcat(result, table_list->names[i]);
        }
        
        duckdb_vector_assign_string_element_len(output, row, result, total_len);
        
        free(result);
        free(file_path);
        ags_free_table_list(table_list);
    }
}

// Parse soil/rock description function
static void parse_description_function(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    idx_t input_size = duckdb_data_chunk_get_size(input);
    
    duckdb_vector description_vec = duckdb_data_chunk_get_vector(input, 0);
    duckdb_string_t* description_data = (duckdb_string_t*)duckdb_vector_get_data(description_vec);
    
    for (idx_t row = 0; row < input_size; row++) {
        // Get the description string
        const char* description_str = duckdb_string_t_data(&description_data[row]);
        
        // Allocate a null-terminated copy for the C API
        uint32_t description_len = duckdb_string_t_length(description_data[row]);
        char* description = (char*)malloc(description_len + 1);
        memcpy(description, description_str, description_len);
        description[description_len] = '\0';
        
        // Parse the description
        const char* result_json = desc_parser_parse(description);
        if (!result_json) {
            duckdb_vector_assign_string_element(output, row, "{\"error\":\"Failed to parse description\"}");
            free(description);
            continue;
        }
        
        // Assign the result
        duckdb_vector_assign_string_element_len(output, row, result_json, strlen(result_json));
        
        // Clean up
        desc_parser_free_result(result_json);
        free(description);
    }
}

// Structure to hold bind data for get_geology table function
typedef struct {
    CGeologyResult* result;
    idx_t current_polygon;
} geology_bind_data;

// Cleanup function for geology bind data
static void get_geology_cleanup(void* bind_data_ptr) {
    if (bind_data_ptr) {
        geology_bind_data* bind_data = (geology_bind_data*)bind_data_ptr;
        if (bind_data->result) {
            wms_free_geology(bind_data->result);
        }
        duckdb_free(bind_data);
    }
}

// Table function bind for get_bedrock_geology
static void get_bedrock_geology_bind(duckdb_bind_info info) {
    // Get parameter count first
    idx_t param_count = duckdb_bind_get_parameter_count(info);
    
    if (param_count != 4) {
        duckdb_bind_set_error(info, "get_bedrock_geology requires exactly 4 parameters (xmin, ymin, xmax, ymax)");
        return;
    }
    
    // Get parameters: xmin, ymin, xmax, ymax (required)
    duckdb_value xmin_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value ymin_val = duckdb_bind_get_parameter(info, 1);
    duckdb_value xmax_val = duckdb_bind_get_parameter(info, 2);
    duckdb_value ymax_val = duckdb_bind_get_parameter(info, 3);
    
    double xmin = duckdb_get_double(xmin_val);
    double ymin = duckdb_get_double(ymin_val);
    double xmax = duckdb_get_double(xmax_val);
    double ymax = duckdb_get_double(ymax_val);
    
    // Default values - not using optional parameters for now
    uint32_t width = 512;
    uint32_t height = 512;
    double simplify_epsilon = 2.0;
    
    // Call the Zig function to get bedrock geology data
    CGeologyResult* result = wms_get_bedrock_geology(xmin, ymin, xmax, ymax, width, height, simplify_epsilon);
    
    if (!result) {
        duckdb_bind_set_error(info, "Failed to fetch bedrock geology data");
        return;
    }
    
    // Check for error message
    if (result->error_message && strlen(result->error_message) > 0) {
        duckdb_bind_set_error(info, result->error_message);
        wms_free_geology(result);
        return;
    }
    
    // Define output columns
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type ubigint_type = duckdb_create_logical_type(DUCKDB_TYPE_UBIGINT);
    duckdb_logical_type utinyint_type = duckdb_create_logical_type(DUCKDB_TYPE_UTINYINT);
    
    duckdb_bind_add_result_column(info, "wkt", varchar_type);
    duckdb_bind_add_result_column(info, "color_r", utinyint_type);
    duckdb_bind_add_result_column(info, "color_g", utinyint_type);
    duckdb_bind_add_result_column(info, "color_b", utinyint_type);
    duckdb_bind_add_result_column(info, "color_a", utinyint_type);
    duckdb_bind_add_result_column(info, "point_count", ubigint_type);
    duckdb_bind_add_result_column(info, "simplified_point_count", ubigint_type);
    
    // BGS metadata columns
    duckdb_bind_add_result_column(info, "lex_d", varchar_type);
    duckdb_bind_add_result_column(info, "rcs_d", varchar_type);
    duckdb_bind_add_result_column(info, "max_period", varchar_type);
    duckdb_bind_add_result_column(info, "min_period", varchar_type);
    duckdb_bind_add_result_column(info, "max_age", varchar_type);
    duckdb_bind_add_result_column(info, "max_epoch", varchar_type);
    duckdb_bind_add_result_column(info, "max_era", varchar_type);
    duckdb_bind_add_result_column(info, "setting_d", varchar_type);
    duckdb_bind_add_result_column(info, "environm_d", varchar_type);
    
    duckdb_destroy_logical_type(&varchar_type);
    duckdb_destroy_logical_type(&ubigint_type);
    duckdb_destroy_logical_type(&utinyint_type);
    
    // Create bind data
    geology_bind_data* bind_data = (geology_bind_data*)duckdb_malloc(sizeof(geology_bind_data));
    bind_data->result = result;
    bind_data->current_polygon = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, get_geology_cleanup);
}

// Table function bind for get_superficial_geology
static void get_superficial_geology_bind(duckdb_bind_info info) {
    // Get parameter count first
    idx_t param_count = duckdb_bind_get_parameter_count(info);
    
    if (param_count != 4) {
        duckdb_bind_set_error(info, "get_superficial_geology requires exactly 4 parameters (xmin, ymin, xmax, ymax)");
        return;
    }
    
    // Get parameters: xmin, ymin, xmax, ymax (required)
    duckdb_value xmin_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value ymin_val = duckdb_bind_get_parameter(info, 1);
    duckdb_value xmax_val = duckdb_bind_get_parameter(info, 2);
    duckdb_value ymax_val = duckdb_bind_get_parameter(info, 3);
    
    double xmin = duckdb_get_double(xmin_val);
    double ymin = duckdb_get_double(ymin_val);
    double xmax = duckdb_get_double(xmax_val);
    double ymax = duckdb_get_double(ymax_val);
    
    // Default values - not using optional parameters for now
    uint32_t width = 512;
    uint32_t height = 512;
    double simplify_epsilon = 2.0;
    
    // Call the Zig function to get superficial geology data
    CGeologyResult* result = wms_get_superficial_geology(xmin, ymin, xmax, ymax, width, height, simplify_epsilon);
    
    if (!result) {
        duckdb_bind_set_error(info, "Failed to fetch superficial geology data");
        return;
    }
    
    // Check for error message
    if (result->error_message && strlen(result->error_message) > 0) {
        duckdb_bind_set_error(info, result->error_message);
        wms_free_geology(result);
        return;
    }
    
    // Define output columns
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type ubigint_type = duckdb_create_logical_type(DUCKDB_TYPE_UBIGINT);
    duckdb_logical_type utinyint_type = duckdb_create_logical_type(DUCKDB_TYPE_UTINYINT);
    
    duckdb_bind_add_result_column(info, "wkt", varchar_type);
    duckdb_bind_add_result_column(info, "color_r", utinyint_type);
    duckdb_bind_add_result_column(info, "color_g", utinyint_type);
    duckdb_bind_add_result_column(info, "color_b", utinyint_type);
    duckdb_bind_add_result_column(info, "color_a", utinyint_type);
    duckdb_bind_add_result_column(info, "point_count", ubigint_type);
    duckdb_bind_add_result_column(info, "simplified_point_count", ubigint_type);
    
    // BGS metadata columns
    duckdb_bind_add_result_column(info, "lex_d", varchar_type);
    duckdb_bind_add_result_column(info, "rcs_d", varchar_type);
    duckdb_bind_add_result_column(info, "max_period", varchar_type);
    duckdb_bind_add_result_column(info, "min_period", varchar_type);
    duckdb_bind_add_result_column(info, "max_age", varchar_type);
    duckdb_bind_add_result_column(info, "max_epoch", varchar_type);
    duckdb_bind_add_result_column(info, "max_era", varchar_type);
    duckdb_bind_add_result_column(info, "setting_d", varchar_type);
    duckdb_bind_add_result_column(info, "environm_d", varchar_type);
    
    duckdb_destroy_logical_type(&varchar_type);
    duckdb_destroy_logical_type(&ubigint_type);
    duckdb_destroy_logical_type(&utinyint_type);
    
    // Create bind data
    geology_bind_data* bind_data = (geology_bind_data*)duckdb_malloc(sizeof(geology_bind_data));
    bind_data->result = result;
    bind_data->current_polygon = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, get_geology_cleanup);
}

// Table function bind for get_artificial_ground
static void get_artificial_ground_bind(duckdb_bind_info info) {
    // Get parameter count first
    idx_t param_count = duckdb_bind_get_parameter_count(info);
    
    if (param_count != 4) {
        duckdb_bind_set_error(info, "get_artificial_ground requires exactly 4 parameters (xmin, ymin, xmax, ymax)");
        return;
    }
    
    // Get parameters: xmin, ymin, xmax, ymax (required)
    duckdb_value xmin_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value ymin_val = duckdb_bind_get_parameter(info, 1);
    duckdb_value xmax_val = duckdb_bind_get_parameter(info, 2);
    duckdb_value ymax_val = duckdb_bind_get_parameter(info, 3);
    
    double xmin = duckdb_get_double(xmin_val);
    double ymin = duckdb_get_double(ymin_val);
    double xmax = duckdb_get_double(xmax_val);
    double ymax = duckdb_get_double(ymax_val);
    
    // Default values - not using optional parameters for now
    uint32_t width = 512;
    uint32_t height = 512;
    double simplify_epsilon = 2.0;
    
    // Call the Zig function to get artificial ground data
    CGeologyResult* result = wms_get_artificial_ground(xmin, ymin, xmax, ymax, width, height, simplify_epsilon);
    
    if (!result) {
        duckdb_bind_set_error(info, "Failed to fetch artificial ground data");
        return;
    }
    
    // Check for error message
    if (result->error_message && strlen(result->error_message) > 0) {
        duckdb_bind_set_error(info, result->error_message);
        wms_free_geology(result);
        return;
    }
    
    // Define output columns
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type ubigint_type = duckdb_create_logical_type(DUCKDB_TYPE_UBIGINT);
    duckdb_logical_type utinyint_type = duckdb_create_logical_type(DUCKDB_TYPE_UTINYINT);
    
    duckdb_bind_add_result_column(info, "wkt", varchar_type);
    duckdb_bind_add_result_column(info, "color_r", utinyint_type);
    duckdb_bind_add_result_column(info, "color_g", utinyint_type);
    duckdb_bind_add_result_column(info, "color_b", utinyint_type);
    duckdb_bind_add_result_column(info, "color_a", utinyint_type);
    duckdb_bind_add_result_column(info, "point_count", ubigint_type);
    duckdb_bind_add_result_column(info, "simplified_point_count", ubigint_type);
    
    // BGS metadata columns
    duckdb_bind_add_result_column(info, "lex_d", varchar_type);
    duckdb_bind_add_result_column(info, "rcs_d", varchar_type);
    duckdb_bind_add_result_column(info, "max_period", varchar_type);
    duckdb_bind_add_result_column(info, "min_period", varchar_type);
    duckdb_bind_add_result_column(info, "max_age", varchar_type);
    duckdb_bind_add_result_column(info, "max_epoch", varchar_type);
    duckdb_bind_add_result_column(info, "max_era", varchar_type);
    duckdb_bind_add_result_column(info, "setting_d", varchar_type);
    duckdb_bind_add_result_column(info, "environm_d", varchar_type);
    
    duckdb_destroy_logical_type(&varchar_type);
    duckdb_destroy_logical_type(&ubigint_type);
    duckdb_destroy_logical_type(&utinyint_type);
    
    // Create bind data
    geology_bind_data* bind_data = (geology_bind_data*)duckdb_malloc(sizeof(geology_bind_data));
    bind_data->result = result;
    bind_data->current_polygon = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, get_geology_cleanup);
}

// Table function bind for get_linear_features
static void get_linear_features_bind(duckdb_bind_info info) {
    // Get parameter count first
    idx_t param_count = duckdb_bind_get_parameter_count(info);
    
    if (param_count != 4) {
        duckdb_bind_set_error(info, "get_linear_features requires exactly 4 parameters (xmin, ymin, xmax, ymax)");
        return;
    }
    
    // Get parameters: xmin, ymin, xmax, ymax (required)
    duckdb_value xmin_val = duckdb_bind_get_parameter(info, 0);
    duckdb_value ymin_val = duckdb_bind_get_parameter(info, 1);
    duckdb_value xmax_val = duckdb_bind_get_parameter(info, 2);
    duckdb_value ymax_val = duckdb_bind_get_parameter(info, 3);
    
    double xmin = duckdb_get_double(xmin_val);
    double ymin = duckdb_get_double(ymin_val);
    double xmax = duckdb_get_double(xmax_val);
    double ymax = duckdb_get_double(ymax_val);
    
    // Default values - not using optional parameters for now
    uint32_t width = 512;
    uint32_t height = 512;
    double simplify_epsilon = 2.0;
    
    // Call the Zig function to get linear features data
    CGeologyResult* result = wms_get_linear_features(xmin, ymin, xmax, ymax, width, height, simplify_epsilon);
    
    if (!result) {
        duckdb_bind_set_error(info, "Failed to fetch linear features data");
        return;
    }
    
    // Check for error message
    if (result->error_message && strlen(result->error_message) > 0) {
        duckdb_bind_set_error(info, result->error_message);
        wms_free_geology(result);
        return;
    }
    
    // Define output columns
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_logical_type ubigint_type = duckdb_create_logical_type(DUCKDB_TYPE_UBIGINT);
    duckdb_logical_type utinyint_type = duckdb_create_logical_type(DUCKDB_TYPE_UTINYINT);
    
    duckdb_bind_add_result_column(info, "wkt", varchar_type);
    duckdb_bind_add_result_column(info, "color_r", utinyint_type);
    duckdb_bind_add_result_column(info, "color_g", utinyint_type);
    duckdb_bind_add_result_column(info, "color_b", utinyint_type);
    duckdb_bind_add_result_column(info, "color_a", utinyint_type);
    duckdb_bind_add_result_column(info, "point_count", ubigint_type);
    duckdb_bind_add_result_column(info, "simplified_point_count", ubigint_type);
    
    // BGS metadata columns
    duckdb_bind_add_result_column(info, "lex_d", varchar_type);
    duckdb_bind_add_result_column(info, "rcs_d", varchar_type);
    duckdb_bind_add_result_column(info, "max_period", varchar_type);
    duckdb_bind_add_result_column(info, "min_period", varchar_type);
    duckdb_bind_add_result_column(info, "max_age", varchar_type);
    duckdb_bind_add_result_column(info, "max_epoch", varchar_type);
    duckdb_bind_add_result_column(info, "max_era", varchar_type);
    duckdb_bind_add_result_column(info, "setting_d", varchar_type);
    duckdb_bind_add_result_column(info, "environm_d", varchar_type);
    
    duckdb_destroy_logical_type(&varchar_type);
    duckdb_destroy_logical_type(&ubigint_type);
    duckdb_destroy_logical_type(&utinyint_type);
    
    // Create bind data
    geology_bind_data* bind_data = (geology_bind_data*)duckdb_malloc(sizeof(geology_bind_data));
    bind_data->result = result;
    bind_data->current_polygon = 0;
    
    duckdb_bind_set_bind_data(info, bind_data, get_geology_cleanup);
}

// Table function init for get_geology
static void get_geology_init(duckdb_init_info info) {
}

// Table function main for get_geology
static void get_geology_function(duckdb_function_info info, duckdb_data_chunk output) {
    
    geology_bind_data* bind_data = (geology_bind_data*)duckdb_function_get_bind_data(info);
    CGeologyResult* result = bind_data->result;
    
    idx_t output_size = 0;
    idx_t max_rows = duckdb_vector_size();
    
    
    // Fill output chunk with data
    while (bind_data->current_polygon < result->polygon_count && output_size < max_rows) {
        idx_t poly_idx = bind_data->current_polygon;
        CGeologyPolygon* polygon = &result->polygons[poly_idx];
        
        // Get output vectors
        duckdb_vector wkt_vec = duckdb_data_chunk_get_vector(output, 0);
        duckdb_vector color_r_vec = duckdb_data_chunk_get_vector(output, 1);
        duckdb_vector color_g_vec = duckdb_data_chunk_get_vector(output, 2);
        duckdb_vector color_b_vec = duckdb_data_chunk_get_vector(output, 3);
        duckdb_vector color_a_vec = duckdb_data_chunk_get_vector(output, 4);
        duckdb_vector point_count_vec = duckdb_data_chunk_get_vector(output, 5);
        duckdb_vector simplified_count_vec = duckdb_data_chunk_get_vector(output, 6);
        
        // BGS metadata vectors
        duckdb_vector lex_d_vec = duckdb_data_chunk_get_vector(output, 7);
        duckdb_vector rcs_d_vec = duckdb_data_chunk_get_vector(output, 8);
        duckdb_vector max_period_vec = duckdb_data_chunk_get_vector(output, 9);
        duckdb_vector min_period_vec = duckdb_data_chunk_get_vector(output, 10);
        duckdb_vector max_age_vec = duckdb_data_chunk_get_vector(output, 11);
        duckdb_vector max_epoch_vec = duckdb_data_chunk_get_vector(output, 12);
        duckdb_vector max_era_vec = duckdb_data_chunk_get_vector(output, 13);
        duckdb_vector setting_d_vec = duckdb_data_chunk_get_vector(output, 14);
        duckdb_vector environm_d_vec = duckdb_data_chunk_get_vector(output, 15);
        
        // Assign values
        duckdb_vector_assign_string_element_len(wkt_vec, output_size, polygon->wkt, strlen(polygon->wkt));
        
        uint8_t* color_r_data = (uint8_t*)duckdb_vector_get_data(color_r_vec);
        uint8_t* color_g_data = (uint8_t*)duckdb_vector_get_data(color_g_vec);
        uint8_t* color_b_data = (uint8_t*)duckdb_vector_get_data(color_b_vec);
        uint8_t* color_a_data = (uint8_t*)duckdb_vector_get_data(color_a_vec);
        uint64_t* point_count_data = (uint64_t*)duckdb_vector_get_data(point_count_vec);
        uint64_t* simplified_count_data = (uint64_t*)duckdb_vector_get_data(simplified_count_vec);
        
        color_r_data[output_size] = polygon->color_r;
        color_g_data[output_size] = polygon->color_g;
        color_b_data[output_size] = polygon->color_b;
        color_a_data[output_size] = polygon->color_a;
        point_count_data[output_size] = polygon->point_count;
        simplified_count_data[output_size] = polygon->simplified_point_count;
        
        // Assign BGS metadata
        duckdb_vector_assign_string_element_len(lex_d_vec, output_size, polygon->lex_d, strlen(polygon->lex_d));
        duckdb_vector_assign_string_element_len(rcs_d_vec, output_size, polygon->rcs_d, strlen(polygon->rcs_d));
        duckdb_vector_assign_string_element_len(max_period_vec, output_size, polygon->max_period, strlen(polygon->max_period));
        duckdb_vector_assign_string_element_len(min_period_vec, output_size, polygon->min_period, strlen(polygon->min_period));
        duckdb_vector_assign_string_element_len(max_age_vec, output_size, polygon->max_age, strlen(polygon->max_age));
        duckdb_vector_assign_string_element_len(max_epoch_vec, output_size, polygon->max_epoch, strlen(polygon->max_epoch));
        duckdb_vector_assign_string_element_len(max_era_vec, output_size, polygon->max_era, strlen(polygon->max_era));
        duckdb_vector_assign_string_element_len(setting_d_vec, output_size, polygon->setting_d, strlen(polygon->setting_d));
        duckdb_vector_assign_string_element_len(environm_d_vec, output_size, polygon->environm_d, strlen(polygon->environm_d));
        
        output_size++;
        bind_data->current_polygon++;
    }
    
    duckdb_data_chunk_set_size(output, output_size);
    
}

// Extension version function
static void extension_version_function(duckdb_function_info info, duckdb_data_chunk input, duckdb_vector output) {
    idx_t input_size = duckdb_data_chunk_get_size(input);
    const char *version = "v1.0.0-ags";

    for (idx_t row = 0; row < input_size; row++) {
        duckdb_vector_assign_string_element_len(output, row, version, strlen(version));
    }
}

// Extension initialization
DUCKDB_EXTENSION_ENTRYPOINT(duckdb_connection conn, duckdb_extension_info info, struct duckdb_extension_access *access) {
    
    // Register read_ags table function
    
    duckdb_table_function read_ags_func = duckdb_create_table_function();
    duckdb_table_function_set_name(read_ags_func, "read_ags");
    
    // Add parameters: file_path (VARCHAR), table_name (VARCHAR)
    duckdb_logical_type varchar_type = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_table_function_add_parameter(read_ags_func, varchar_type);
    duckdb_table_function_add_parameter(read_ags_func, varchar_type);
    duckdb_destroy_logical_type(&varchar_type);
    
    // Set function pointers
    duckdb_table_function_set_bind(read_ags_func, ags_read_bind);
    duckdb_table_function_set_init(read_ags_func, ags_read_init);
    duckdb_table_function_set_function(read_ags_func, ags_read_function);
    
    if (duckdb_register_table_function(conn, read_ags_func) == DuckDBError) {
        access->set_error(info, "Failed to register read_ags function");
        duckdb_destroy_table_function(&read_ags_func);
        return false;
    }
    duckdb_destroy_table_function(&read_ags_func);
    
    
    // Register ags_list_tables scalar function
    
    duckdb_scalar_function list_func = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(list_func, "ags_list_tables");
    
    duckdb_logical_type varchar_type2 = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_scalar_function_add_parameter(list_func, varchar_type2);
    duckdb_scalar_function_set_return_type(list_func, varchar_type2);
    duckdb_destroy_logical_type(&varchar_type2);
    
    duckdb_scalar_function_set_function(list_func, ags_list_tables_function);
    
    if (duckdb_register_scalar_function(conn, list_func) == DuckDBError) {
        access->set_error(info, "Failed to register ags_list_tables function");
        duckdb_destroy_scalar_function(&list_func);
        return false;
    }
    duckdb_destroy_scalar_function(&list_func);
    
    
    // Register extension_version function
    
    duckdb_scalar_function ver_func = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(ver_func, "extension_version");
    
    duckdb_logical_type varchar_type3 = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_scalar_function_set_return_type(ver_func, varchar_type3);
    duckdb_destroy_logical_type(&varchar_type3);
    
    duckdb_scalar_function_set_function(ver_func, extension_version_function);
    
    if (duckdb_register_scalar_function(conn, ver_func) == DuckDBError) {
        access->set_error(info, "Failed to register extension_version function");
        duckdb_destroy_scalar_function(&ver_func);
        return false;
    }
    duckdb_destroy_scalar_function(&ver_func);
    
    
    // Register parse_description function
    
    duckdb_scalar_function parse_func = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(parse_func, "parse_description");
    
    duckdb_logical_type varchar_type4 = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_scalar_function_add_parameter(parse_func, varchar_type4);
    duckdb_scalar_function_set_return_type(parse_func, varchar_type4);
    duckdb_destroy_logical_type(&varchar_type4);
    
    duckdb_scalar_function_set_function(parse_func, parse_description_function);
    
    if (duckdb_register_scalar_function(conn, parse_func) == DuckDBError) {
        access->set_error(info, "Failed to register parse_description function");
        duckdb_destroy_scalar_function(&parse_func);
        return false;
    }
    duckdb_destroy_scalar_function(&parse_func);
    
    
    // Register get_geology table function
    
    // Register get_bedrock_geology function
    duckdb_table_function bedrock_geology_func = duckdb_create_table_function();
    
    duckdb_table_function_set_name(bedrock_geology_func, "get_bedrock_geology");
    
    // Add parameters: xmin (DOUBLE), ymin (DOUBLE), xmax (DOUBLE), ymax (DOUBLE)
    duckdb_logical_type double_type = duckdb_create_logical_type(DUCKDB_TYPE_DOUBLE);
    
    duckdb_table_function_add_parameter(bedrock_geology_func, double_type); // xmin
    
    duckdb_table_function_add_parameter(bedrock_geology_func, double_type); // ymin
    
    duckdb_table_function_add_parameter(bedrock_geology_func, double_type); // xmax
    
    duckdb_table_function_add_parameter(bedrock_geology_func, double_type); // ymax
    
    // Set function pointers for bedrock geology
    duckdb_table_function_set_bind(bedrock_geology_func, get_bedrock_geology_bind);
    
    duckdb_table_function_set_init(bedrock_geology_func, get_geology_init);
    
    duckdb_table_function_set_function(bedrock_geology_func, get_geology_function);
    
    
    if (duckdb_register_table_function(conn, bedrock_geology_func) == DuckDBError) {
        duckdb_destroy_logical_type(&double_type);
        access->set_error(info, "Failed to register get_bedrock_geology function");
        duckdb_destroy_table_function(&bedrock_geology_func);
        return false;
    }
    
    
    duckdb_destroy_table_function(&bedrock_geology_func);
    
    
    // Register get_superficial_geology function
    duckdb_table_function superficial_geology_func = duckdb_create_table_function();
    
    duckdb_table_function_set_name(superficial_geology_func, "get_superficial_geology");
    
    duckdb_table_function_add_parameter(superficial_geology_func, double_type); // xmin
    
    duckdb_table_function_add_parameter(superficial_geology_func, double_type); // ymin
    
    duckdb_table_function_add_parameter(superficial_geology_func, double_type); // xmax
    
    duckdb_table_function_add_parameter(superficial_geology_func, double_type); // ymax
    
    duckdb_destroy_logical_type(&double_type);
    
    // Set function pointers for superficial geology
    duckdb_table_function_set_bind(superficial_geology_func, get_superficial_geology_bind);
    
    duckdb_table_function_set_init(superficial_geology_func, get_geology_init);
    
    duckdb_table_function_set_function(superficial_geology_func, get_geology_function);
    
    
    if (duckdb_register_table_function(conn, superficial_geology_func) == DuckDBError) {
        access->set_error(info, "Failed to register get_superficial_geology function");
        duckdb_destroy_table_function(&superficial_geology_func);
        return false;
    }
    
    
    duckdb_destroy_table_function(&superficial_geology_func);
    
    
    // Register get_artificial_ground function
    duckdb_table_function artificial_ground_func = duckdb_create_table_function();
    
    duckdb_table_function_set_name(artificial_ground_func, "get_artificial_ground");
    
    duckdb_logical_type double_type2 = duckdb_create_logical_type(DUCKDB_TYPE_DOUBLE);
    
    duckdb_table_function_add_parameter(artificial_ground_func, double_type2); // xmin
    
    duckdb_table_function_add_parameter(artificial_ground_func, double_type2); // ymin
    
    duckdb_table_function_add_parameter(artificial_ground_func, double_type2); // xmax
    
    duckdb_table_function_add_parameter(artificial_ground_func, double_type2); // ymax
    
    // Set function pointers for artificial ground
    duckdb_table_function_set_bind(artificial_ground_func, get_artificial_ground_bind);
    
    duckdb_table_function_set_init(artificial_ground_func, get_geology_init);
    
    duckdb_table_function_set_function(artificial_ground_func, get_geology_function);
    
    
    if (duckdb_register_table_function(conn, artificial_ground_func) == DuckDBError) {
        duckdb_destroy_logical_type(&double_type2);
        access->set_error(info, "Failed to register get_artificial_ground function");
        duckdb_destroy_table_function(&artificial_ground_func);
        return false;
    }
    
    
    duckdb_destroy_table_function(&artificial_ground_func);
    
    
    // Register get_linear_features function
    duckdb_table_function linear_features_func = duckdb_create_table_function();
    
    duckdb_table_function_set_name(linear_features_func, "get_linear_features");
    
    duckdb_table_function_add_parameter(linear_features_func, double_type2); // xmin
    
    duckdb_table_function_add_parameter(linear_features_func, double_type2); // ymin
    
    duckdb_table_function_add_parameter(linear_features_func, double_type2); // xmax
    
    duckdb_table_function_add_parameter(linear_features_func, double_type2); // ymax
    
    duckdb_destroy_logical_type(&double_type2);
    
    // Set function pointers for linear features
    duckdb_table_function_set_bind(linear_features_func, get_linear_features_bind);
    
    duckdb_table_function_set_init(linear_features_func, get_geology_init);
    
    duckdb_table_function_set_function(linear_features_func, get_geology_function);
    
    
    if (duckdb_register_table_function(conn, linear_features_func) == DuckDBError) {
        access->set_error(info, "Failed to register get_linear_features function");
        duckdb_destroy_table_function(&linear_features_func);
        return false;
    }
    
    
    duckdb_destroy_table_function(&linear_features_func);
    
    
    return true;
}
